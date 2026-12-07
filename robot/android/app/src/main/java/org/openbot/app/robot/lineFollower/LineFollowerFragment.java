package org.openbot.app.robot.lineFollower;

import android.annotation.SuppressLint;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Size;
import android.view.LayoutInflater;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.AdapterView;
import android.widget.ArrayAdapter;
import android.widget.LinearLayout;
import android.widget.SeekBar;
import android.widget.Spinner;
import android.widget.TextView;
import android.widget.Toast;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.camera.core.CameraSelector;
import androidx.camera.core.ImageProxy;
import androidx.navigation.Navigation;
import com.google.android.material.bottomsheet.BottomSheetBehavior;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicReference;
import org.openbot.app.robot.R;
import org.openbot.app.robot.common.CameraFragment;
import org.openbot.app.robot.databinding.FragmentLineFollowerBinding;
import org.openbot.app.robot.env.ImageUtils;
import org.openbot.app.robot.lineFollower.LineFollowerState.StopReason;
import org.openbot.app.robot.utils.Constants;
import org.openbot.app.robot.utils.MovingAverage;
import org.openbot.app.robot.vehicle.Control;
import org.opencv.android.OpenCVLoader;
import org.opencv.android.Utils;
import org.opencv.core.Core;
import org.opencv.core.Mat;
import timber.log.Timber;

public class LineFollowerFragment extends CameraFragment {
  // Portrait order; CameraFragment swaps it to 320x180 in landscape (16:9 like the preview).
  private static final Size ANALYSIS_SIZE = new Size(180, 320);
  private static final long UI_UPDATE_INTERVAL_MS = 500;
  private static final long MASK_UPDATE_INTERVAL_MS = 200;
  private static final long WATCHDOG_INTERVAL_MS = 100;
  private static final long LOW_FPS_STOP_MS = 1000;
  // Controller drive input above this takes over from the line follower.
  private static final float MANUAL_OVERRIDE_MIN = 0.05f;
  private static final String[] RANGE_LABELS = {
    "H min", "H max", "S min", "S max", "V min", "V max"
  };

  private FragmentLineFollowerBinding binding;
  private boolean openCvReady;
  private final Handler mainHandler = new Handler(Looper.getMainLooper());

  // UI thread state.
  private LineFollowerSettings settings;
  private boolean calibrating;
  private boolean updatingUi;
  private final SeekBar[] rangeSeeks = new SeekBar[6];
  private final TextView[] rangeLabels = new TextView[6];
  private final List<Slider> sliders = new ArrayList<>();
  private final List<Slider> simpleOnly = new ArrayList<>();
  private final List<Slider> pidOnly = new ArrayList<>();

  // Handed from the UI thread to the camera thread.
  private final AtomicReference<LineFollowerSettings> pendingSettings = new AtomicReference<>();
  private final AtomicReference<float[]> pendingTap = new AtomicReference<>();
  private volatile boolean showMask;
  private volatile boolean resetTrackerRequested;
  private volatile int imageWidth;
  private volatile int imageHeight;
  private volatile long lastProcessedMs;
  private volatile double latencyMs;
  private volatile Control lastCommand = LineFollowerController.STOP;

  // Driving: state changes and motor commands happen under driveLock so a stop is never undone.
  private final Object driveLock = new Object();
  private final LineFollowerController controller = new LineFollowerController(new LineSteering());
  private final MotorCommandLimiter limiter = new MotorCommandLimiter();

  // Camera thread state, guarded by frameLock.
  private final Object frameLock = new Object();
  private boolean viewDestroyed;
  private Mat raw;
  private Mat upright;
  private LineDetector detector;
  private final Bitmap[] maskBitmaps = new Bitmap[2];
  private int maskIndex;
  private long lastMaskMs;
  private double lineCoverage;
  private LineFollowerSettings activeSettings = new LineFollowerSettings();
  private final LineCandidates candidates = new LineCandidates();
  private final LineTracker tracker = new LineTracker();
  private BirdsEyeMapper birdsEye;
  private final int[] roiTop = new int[LineCandidates.ROI_COUNT];
  private final int[] roiBottom = new int[LineCandidates.ROI_COUNT];
  private volatile LineTrackingResult lastResult;
  private final MovingAverage processingMs = new MovingAverage(30);
  private double avgFrameIntervalMs;
  private long lastFrameTimeMs;
  private long lowFpsSinceMs;
  private long lastUiUpdateMs;

  @Override
  public void onCreate(@Nullable Bundle savedInstanceState) {
    super.onCreate(savedInstanceState);
    openCvReady = OpenCVLoader.initLocal();
    if (!openCvReady) Timber.e("OpenCV failed to load");
  }

  @Override
  public View onCreateView(
      @NonNull LayoutInflater inflater, ViewGroup container, Bundle savedInstanceState) {
    binding = FragmentLineFollowerBinding.inflate(inflater, container, false);
    return inflateFragment(binding, inflater, container);
  }

  @Override
  public void onViewCreated(@NonNull View view, @Nullable Bundle savedInstanceState) {
    super.onViewCreated(view, savedInstanceState);
    binding.opencvStatus.setText(
        openCvReady
            ? getString(R.string.line_follower_opencv_ready, Core.VERSION)
            : getString(R.string.line_follower_opencv_failed));
    setupConnectionToggles();
    vehicle.setSpeedMultiplier(preferencesManager.getSpeedMode());

    settings = preferencesManager.getLineFollowerSettings();
    setupDriveUi();
    setupSettingsUi();
    setupAdvancedUi();
    showCalibrationStatus(false);
    pushSettings();
    updateStateUi();

    BottomSheetBehavior.from(binding.lineFollowerBottomSheet)
        .setState(BottomSheetBehavior.STATE_EXPANDED);
    setAnalyserResolution(ANALYSIS_SIZE);
  }

  private void setupConnectionToggles() {
    boolean usb = vehicle.getConnectionType().equals("USB");
    binding.usbToggle.setVisibility(usb ? View.VISIBLE : View.GONE);
    binding.bleToggle.setVisibility(usb ? View.GONE : View.VISIBLE);
    binding.usbToggle.setChecked(vehicle.isUsbConnected());
    binding.bleToggle.setChecked(vehicle.bleConnected());
    mViewModel
        .getUsbStatus()
        .observe(getViewLifecycleOwner(), status -> binding.usbToggle.setChecked(status));
    binding.usbToggle.setOnClickListener(
        v -> {
          binding.usbToggle.setChecked(vehicle.isUsbConnected());
          Navigation.findNavController(requireView()).navigate(R.id.open_usb_fragment);
        });
    binding.bleToggle.setOnClickListener(
        v -> {
          binding.bleToggle.setChecked(vehicle.bleConnected());
          Navigation.findNavController(requireView()).navigate(R.id.open_bluetooth_fragment);
        });
  }

  // ---- Start / Pause / Stop ----

  private void setupDriveUi() {
    binding.startButton.setOnClickListener(v -> startRobot());
    binding.pauseButton.setOnClickListener(v -> stopRobot(StopReason.PAUSED));
    binding.stopButton.setOnClickListener(v -> stopRobot(StopReason.USER));

    LinearLayout drive = binding.driveContainer;
    addSlider(
        drive,
        null,
        0,
        1,
        100,
        () -> settings.baseSpeed,
        value -> settings.baseSpeed = value,
        value -> getString(R.string.line_follower_speed, Math.round(value * 100)));
    addSlider(
        drive,
        null,
        0.2,
        2,
        18,
        () -> settings.steeringGain,
        value -> settings.steeringGain = value,
        value -> getString(R.string.line_follower_steering, value));
  }

  private boolean isConnected() {
    return vehicle.isUsbConnected() || vehicle.bleConnected();
  }

  private void startRobot() {
    if (!isConnected()) {
      toast(R.string.line_follower_connect_first);
      return;
    }
    boolean started;
    synchronized (driveLock) {
      limiter.reset();
      limiter.setIntervalMs(
          vehicle.isUsbConnected()
              ? MotorCommandLimiter.USB_INTERVAL_MS
              : MotorCommandLimiter.BLUETOOTH_INTERVAL_MS);
      started = controller.start();
    }
    if (!started) {
      toast(
          calibrating
              ? R.string.line_follower_finish_calibration
              : R.string.line_follower_camera_not_ready);
      return;
    }
    lowFpsSinceMs = 0;
    emitNetworkStatus(true);
    updateStateUi();
  }

  /** Stops on the UI thread; manual override leaves the motors to the controller. */
  private void stopRobot(StopReason reason) {
    boolean wasRunning;
    synchronized (driveLock) {
      wasRunning = controller.getState().isRunning();
      controller.stop(reason);
      if (reason != StopReason.MANUAL_OVERRIDE) sendStop();
    }
    if (reason == StopReason.USER) resetTrackerRequested = true;
    if (wasRunning) emitNetworkStatus(false);
    updateStateUi();
  }

  // Caller holds driveLock.
  private void sendStop() {
    limiter.reset();
    vehicle.setControl(0, 0);
    lastCommand = LineFollowerController.STOP;
  }

  @Override
  protected void handleNetworkCommand() {
    mainHandler.post(
        () -> {
          if (controller.getState().isRunning()) stopRobot(StopReason.USER);
          else startRobot();
        });
  }

  @Override
  protected boolean isNetworkModeEnabled() {
    return controller.getState().isRunning();
  }

  @Override
  protected void processControllerKeyData(String command) {
    if (!Constants.CMD_DRIVE.equals(command)) return;
    Control c = vehicle.getControl();
    boolean moving =
        c != null
            && (Math.abs(c.getLeft()) > MANUAL_OVERRIDE_MIN
                || Math.abs(c.getRight()) > MANUAL_OVERRIDE_MIN);
    if (moving && controller.getState().isRunning()) {
      mainHandler.post(() -> stopRobot(StopReason.MANUAL_OVERRIDE));
    }
  }

  @Override
  protected void processUSBData(String data) {}

  private final Runnable watchdog =
      new Runnable() {
        @Override
        public void run() {
          if (binding == null || !isAdded()) return;
          boolean stopped;
          synchronized (driveLock) {
            stopped =
                controller.check(SystemClock.elapsedRealtime(), lastProcessedMs, isConnected());
            if (stopped) sendStop();
          }
          if (stopped) {
            emitNetworkStatus(false);
            updateStateUi();
          }
          binding.connectionText.setText(
              isConnected()
                  ? R.string.line_follower_robot_connected
                  : R.string.line_follower_robot_not_connected);
          mainHandler.postDelayed(this, WATCHDOG_INTERVAL_MS);
        }
      };

  private void updateStateUi() {
    if (binding == null) return;
    LineFollowerState state = controller.getState();
    String text = getString(stateLabel(state));
    StopReason reason = controller.getStopReason();
    if ((state == LineFollowerState.STOPPED || state == LineFollowerState.ERROR)
        && reason != StopReason.NONE) {
      text += " · " + getString(reasonLabel(reason));
    }
    binding.stateText.setText(text);
    binding.startButton.setEnabled(!state.isRunning());
    binding.pauseButton.setEnabled(state.isRunning());
    binding.calibrateButton.setEnabled(!state.isRunning());
  }

  private static int stateLabel(LineFollowerState state) {
    switch (state) {
      case CALIBRATING:
        return R.string.line_follower_state_calibrating;
      case READY:
        return R.string.line_follower_state_ready;
      case TRACKING:
        return R.string.line_follower_state_tracking;
      case LINE_LOST:
        return R.string.line_follower_state_line_lost;
      case PIVOTING:
        return R.string.line_follower_state_pivoting;
      case RECOVERING:
        return R.string.line_follower_state_recovering;
      case STOPPED:
        return R.string.line_follower_state_stopped;
      case ERROR:
        return R.string.line_follower_state_error;
      default:
        return R.string.line_follower_state_idle;
    }
  }

  private static int reasonLabel(StopReason reason) {
    switch (reason) {
      case PAUSED:
        return R.string.line_follower_reason_paused;
      case LINE_ENDED:
        return R.string.line_follower_reason_line_ended;
      case CAMERA_STALLED:
        return R.string.line_follower_reason_camera;
      case CONNECTION_LOST:
        return R.string.line_follower_reason_connection;
      case LOW_FPS:
        return R.string.line_follower_reason_low_fps;
      case MANUAL_OVERRIDE:
        return R.string.line_follower_reason_manual;
      case ERROR:
        return R.string.line_follower_reason_error;
      default:
        return R.string.line_follower_reason_user;
    }
  }

  private static int stateColor(LineFollowerState state) {
    switch (state) {
      case TRACKING:
        return Color.argb(200, 46, 125, 50);
      case RECOVERING:
      case LINE_LOST:
      case PIVOTING:
        return Color.argb(200, 239, 108, 0);
      case ERROR:
        return Color.argb(200, 198, 40, 40);
      default:
        return Color.argb(200, 69, 90, 100);
    }
  }

  // ---- Setup section ----

  @SuppressLint("ClickableViewAccessibility")
  private void setupSettingsUi() {
    binding.modeSpinner.setSelection(settings.mode.ordinal());
    onSelected(
        binding.modeSpinner,
        position -> {
          settings.mode = DetectionMode.values()[position];
          pushSettings();
        });

    binding.colourSpinner.setSelection(settings.preset.ordinal());
    onSelected(
        binding.colourSpinner,
        position -> {
          ColorPreset preset = ColorPreset.values()[position];
          if (preset == settings.preset) return;
          settings.preset = preset;
          updateRangeSeeks();
          pushSettings();
        });

    binding.cameraViewSpinner.setSelection(settings.cameraView.ordinal());
    onSelected(
        binding.cameraViewSpinner,
        position -> {
          settings.cameraView = LineFollowerSettings.CameraView.values()[position];
          pushSettings();
        });

    String[] tilts = new String[LineFollowerSettings.TILT_OPTIONS_DEG.length];
    int tiltIndex = 0;
    for (int i = 0; i < tilts.length; i++) {
      tilts[i] = LineFollowerSettings.TILT_OPTIONS_DEG[i] + "°";
      if (LineFollowerSettings.TILT_OPTIONS_DEG[i] == settings.tiltDeg) tiltIndex = i;
    }
    ArrayAdapter<String> tiltAdapter =
        new ArrayAdapter<>(requireContext(), android.R.layout.simple_spinner_item, tilts);
    tiltAdapter.setDropDownViewResource(android.R.layout.simple_dropdown_item_1line);
    binding.tiltSpinner.setAdapter(tiltAdapter);
    binding.tiltSpinner.setSelection(tiltIndex);
    onSelected(
        binding.tiltSpinner,
        position -> {
          settings.tiltDeg = LineFollowerSettings.TILT_OPTIONS_DEG[position];
          pushSettings();
        });

    binding.sensitivitySeek.setProgress(settings.sensitivity);
    binding.sensitivityLabel.setText(
        getString(R.string.line_follower_sensitivity, settings.sensitivity));
    onProgress(
        binding.sensitivitySeek,
        progress -> {
          settings.sensitivity = progress;
          binding.sensitivityLabel.setText(getString(R.string.line_follower_sensitivity, progress));
          if (settings.preset == ColorPreset.CUSTOM && settings.isCalibrated()) {
            settings.applyCalibration();
            updateRangeSeeks();
          }
          pushSettings();
        });

    binding.minAreaSeek.setMax(LineFollowerSettings.MAX_MIN_CONTOUR_AREA);
    binding.minAreaSeek.setProgress(settings.minContourArea);
    binding.minAreaLabel.setText(
        getString(R.string.line_follower_min_area, settings.minContourArea));
    onProgress(
        binding.minAreaSeek,
        progress -> {
          settings.minContourArea = progress;
          binding.minAreaLabel.setText(getString(R.string.line_follower_min_area, progress));
          pushSettings();
        });

    buildRangeSeeks();
    binding.manualRangeToggle.setOnCheckedChangeListener(
        (b, checked) ->
            binding.manualRangeContainer.setVisibility(checked ? View.VISIBLE : View.GONE));

    binding.showMask.setOnCheckedChangeListener(
        (b, checked) -> {
          showMask = checked;
          binding.maskPreview.setVisibility(checked ? View.VISIBLE : View.GONE);
        });

    binding.calibrateButton.setOnClickListener(
        v -> {
          calibrating = true;
          controller.setCalibrating(true);
          binding.calibrationStatus.setText(R.string.line_follower_calibrate_hint);
          updateStateUi();
        });
    binding.touchLayer.setOnTouchListener(
        (v, event) -> {
          if (!calibrating || event.getAction() != MotionEvent.ACTION_UP) return calibrating;
          onCalibrationTap(event.getX(), event.getY());
          return true;
        });

    binding.saveButton.setOnClickListener(
        v -> {
          preferencesManager.setLineFollowerSettings(settings);
          showCalibrationStatus(false);
          toast(R.string.line_follower_saved);
        });
  }

  private void buildRangeSeeks() {
    LinearLayout container = binding.manualRangeContainer;
    for (int i = 0; i < 6; i++) {
      TextView label = new TextView(requireContext());
      label.setTextColor(Color.BLACK);
      SeekBar seek = new SeekBar(requireContext());
      seek.setMax(i < 2 ? HsvRange.H_MAX : HsvRange.SV_MAX);
      container.addView(label);
      container.addView(seek);
      rangeLabels[i] = label;
      rangeSeeks[i] = seek;
      onProgress(seek, progress -> onManualRangeChanged());
    }
    updateRangeSeeks();
  }

  private void updateRangeSeeks() {
    HsvRange r = settings.activeRange();
    int[] values = {r.hMin, r.hMax, r.sMin, r.sMax, r.vMin, r.vMax};
    updatingUi = true;
    for (int i = 0; i < 6; i++) {
      rangeSeeks[i].setProgress(values[i]);
      rangeLabels[i].setText(RANGE_LABELS[i] + ": " + values[i]);
    }
    updatingUi = false;
  }

  private void onManualRangeChanged() {
    int[] v = new int[6];
    for (int i = 0; i < 6; i++) {
      v[i] = rangeSeeks[i].getProgress();
      rangeLabels[i].setText(RANGE_LABELS[i] + ": " + v[i]);
    }
    settings.customRange = new HsvRange(v[0], v[1], v[2], v[3], v[4], v[5]);
    if (settings.preset != ColorPreset.CUSTOM) {
      settings.preset = ColorPreset.CUSTOM;
      binding.colourSpinner.setSelection(ColorPreset.CUSTOM.ordinal());
    }
    pushSettings();
  }

  private PreviewMapper previewMapper() {
    if (imageWidth == 0 || imageHeight == 0) return null;
    boolean fitStart = ImageUtils.getScreenOrientation(requireActivity()) % 180 != 90;
    boolean mirrored = lensFacing == CameraSelector.LENS_FACING_FRONT;
    return new PreviewMapper(
        binding.touchLayer.getWidth(),
        binding.touchLayer.getHeight(),
        imageWidth,
        imageHeight,
        fitStart,
        mirrored);
  }

  private void onCalibrationTap(float viewX, float viewY) {
    PreviewMapper mapper = previewMapper();
    if (mapper == null) return;
    float[] point = mapper.viewToImage(viewX, viewY);
    if (point == null) {
      binding.calibrationStatus.setText(R.string.line_follower_tap_on_picture);
      return;
    }
    pendingTap.set(point);
  }

  /** Called on the UI thread with samples taken on the camera thread. */
  private void onSamples(HsvSampler.Samples samples) {
    if (samples == null) {
      binding.calibrationStatus.setText(R.string.line_follower_sample_failed);
      return;
    }
    HsvCalibrator.Result result =
        HsvCalibrator.calibrate(samples.line, samples.floor, settings.sensitivity);
    if (!result.isUsable()) {
      binding.calibrationStatus.setText(
          getString(R.string.line_follower_calibration_failed, result.separation));
      return;
    }
    calibrating = false;
    controller.setCalibrating(false);
    settings.lineSample = samples.line;
    settings.floorSample = samples.floor;
    settings.applyCalibration();
    binding.colourSpinner.setSelection(ColorPreset.CUSTOM.ordinal());
    updateRangeSeeks();
    pushSettings();
    showCalibrationStatus(true);
    binding.showMask.setChecked(true);
    updateStateUi();
  }

  private void showCalibrationStatus(boolean unsaved) {
    if (!settings.isCalibrated()) {
      binding.calibrationStatus.setText(R.string.line_follower_not_calibrated);
      return;
    }
    int text =
        unsaved ? R.string.line_follower_calibrated_unsaved : R.string.line_follower_calibrated;
    binding.calibrationStatus.setText(getString(text, settings.customRange.toString()));
  }

  // ---- Advanced section ----

  private void setupAdvancedUi() {
    binding.advancedToggle.setOnCheckedChangeListener(
        (b, checked) ->
            binding.advancedContainer.setVisibility(checked ? View.VISIBLE : View.GONE));
    binding.steeringModeSpinner.setSelection(settings.steeringMode.ordinal());
    onSelected(
        binding.steeringModeSpinner,
        position -> {
          settings.steeringMode = LineSteering.Mode.values()[position];
          updateSteeringModeUi();
          pushSettings();
        });

    LinearLayout c = binding.advancedSliders;
    addSlider(
        c,
        null,
        0,
        3,
        60,
        () -> settings.kAngle,
        v -> settings.kAngle = v,
        v -> getString(R.string.line_follower_angle_weight, v));
    addSlider(
        c,
        null,
        0,
        3,
        60,
        () -> settings.kPos,
        v -> settings.kPos = v,
        v -> getString(R.string.line_follower_position_weight, v));
    addSlider(
        c,
        simpleOnly,
        0,
        1,
        50,
        () -> settings.kD,
        v -> settings.kD = v,
        v -> getString(R.string.line_follower_damping, v));
    addSlider(
        c,
        pidOnly,
        0,
        3,
        60,
        () -> settings.kp,
        v -> settings.kp = v,
        v -> String.format(Locale.US, "Kp: %.2f", v));
    addSlider(
        c,
        pidOnly,
        0,
        2,
        40,
        () -> settings.ki,
        v -> settings.ki = v,
        v -> String.format(Locale.US, "Ki: %.2f", v));
    addSlider(
        c,
        pidOnly,
        0,
        1,
        50,
        () -> settings.kd,
        v -> settings.kd = v,
        v -> String.format(Locale.US, "Kd: %.2f", v));
    addSlider(
        c,
        null,
        0.1,
        1,
        18,
        () -> settings.maxCorrection,
        v -> settings.maxCorrection = v,
        v -> getString(R.string.line_follower_max_correction, v));
    addSlider(
        c,
        null,
        -1,
        0.5,
        30,
        () -> settings.minSpeed,
        v -> settings.minSpeed = Math.min(v, settings.maxSpeed),
        v -> getString(R.string.line_follower_min_speed, v));
    addSlider(
        c,
        null,
        0.1,
        1,
        18,
        () -> settings.maxSpeed,
        v -> settings.maxSpeed = Math.max(v, settings.minSpeed),
        v -> getString(R.string.line_follower_max_speed, v));
    addSlider(
        c,
        null,
        LineFollowerSettings.MIN_MAX_FPS,
        30,
        30 - LineFollowerSettings.MIN_MAX_FPS,
        () -> settings.maxFps,
        v -> settings.maxFps = (int) Math.round(v),
        v -> getString(R.string.line_follower_max_fps, (int) Math.round(v)));
    for (int i = 0; i < LineCandidates.ROI_COUNT; i++) {
      int roi = i;
      int label =
          i == 0
              ? R.string.line_follower_roi_bottom
              : i == 1 ? R.string.line_follower_roi_middle : R.string.line_follower_roi_top;
      addSlider(
          c,
          null,
          10,
          95,
          85,
          () -> settings.roiCentersPct[roi],
          v -> setRoiCenter(roi, (int) Math.round(v)),
          v -> getString(label, (int) Math.round(v)));
    }
    addSlider(
        c,
        null,
        4,
        30,
        26,
        () -> settings.roiHeightPct,
        v -> settings.roiHeightPct = (int) Math.round(v),
        v -> getString(R.string.line_follower_roi_height, (int) Math.round(v)));

    binding.resetAdvancedButton.setOnClickListener(
        v -> {
          LineFollowerSettings d = new LineFollowerSettings();
          settings.steeringMode = d.steeringMode;
          settings.kAngle = d.kAngle;
          settings.kPos = d.kPos;
          settings.kD = d.kD;
          settings.kp = d.kp;
          settings.ki = d.ki;
          settings.kd = d.kd;
          settings.baseSpeed = d.baseSpeed;
          settings.steeringGain = d.steeringGain;
          settings.maxCorrection = d.maxCorrection;
          settings.minSpeed = d.minSpeed;
          settings.maxSpeed = d.maxSpeed;
          settings.maxFps = d.maxFps;
          settings.roiCentersPct = d.roiCentersPct.clone();
          settings.roiHeightPct = d.roiHeightPct;
          binding.steeringModeSpinner.setSelection(settings.steeringMode.ordinal());
          refreshSliders();
          pushSettings();
        });
    updateSteeringModeUi();
  }

  // Keeps ROIs ordered bottom > middle > top with a 5 % gap.
  private void setRoiCenter(int roi, int value) {
    int[] c = settings.roiCentersPct;
    int max = roi == 0 ? 95 : c[roi - 1] - 5;
    int min = roi == LineCandidates.ROI_COUNT - 1 ? 10 : c[roi + 1] + 5;
    c[roi] = Math.max(min, Math.min(max, value));
  }

  private void updateSteeringModeUi() {
    boolean pid = settings.steeringMode == LineSteering.Mode.PID;
    for (Slider s : simpleOnly) s.setVisible(!pid);
    for (Slider s : pidOnly) s.setVisible(pid);
  }

  private void refreshSliders() {
    updatingUi = true;
    for (Slider s : sliders) s.refresh();
    updatingUi = false;
  }

  private interface DoubleGetter {
    double get();
  }

  private interface DoubleSetter {
    void set(double value);
  }

  private interface Formatter {
    String format(double value);
  }

  /** A labelled SeekBar mapped to a value range; changes are applied live. */
  private final class Slider {
    final TextView label;
    final SeekBar seek;
    final double min;
    final double max;
    final int steps;
    final DoubleGetter getter;
    final Formatter formatter;

    Slider(
        TextView label,
        SeekBar seek,
        double min,
        double max,
        int steps,
        DoubleGetter getter,
        Formatter formatter) {
      this.label = label;
      this.seek = seek;
      this.min = min;
      this.max = max;
      this.steps = steps;
      this.getter = getter;
      this.formatter = formatter;
    }

    double valueAt(int progress) {
      return min + (max - min) * progress / steps;
    }

    void refresh() {
      double value = getter.get();
      seek.setProgress((int) Math.round((value - min) / (max - min) * steps));
      label.setText(formatter.format(value));
    }

    void setVisible(boolean visible) {
      int v = visible ? View.VISIBLE : View.GONE;
      label.setVisibility(v);
      seek.setVisibility(v);
    }
  }

  private void addSlider(
      LinearLayout container,
      @Nullable List<Slider> group,
      double min,
      double max,
      int steps,
      DoubleGetter getter,
      DoubleSetter setter,
      Formatter formatter) {
    TextView label = new TextView(requireContext());
    label.setTextColor(Color.BLACK);
    SeekBar seek = new SeekBar(requireContext());
    seek.setMax(steps);
    container.addView(label);
    container.addView(seek);
    Slider slider = new Slider(label, seek, min, max, steps, getter, formatter);
    sliders.add(slider);
    if (group != null) group.add(slider);
    onProgress(
        seek,
        progress -> {
          setter.set(slider.valueAt(progress));
          slider.refresh();
          pushSettings();
        });
    updatingUi = true;
    slider.refresh();
    updatingUi = false;
  }

  private void pushSettings() {
    settings.clampSteering();
    pendingSettings.set(settings.copy());
  }

  // ---- Lifecycle ----

  @Override
  public void onResume() {
    super.onResume();
    binding.bleToggle.setChecked(vehicle.bleConnected());
    mainHandler.removeCallbacks(watchdog);
    mainHandler.post(watchdog);
  }

  @Override
  public void onPause() {
    mainHandler.removeCallbacks(watchdog);
    // Safety: no motor command survives leaving the screen.
    if (controller.getState().isRunning()) {
      stopRobot(StopReason.PAUSED);
    } else {
      synchronized (driveLock) {
        sendStop();
      }
    }
    super.onPause();
  }

  @Override
  public void onDestroyView() {
    mainHandler.removeCallbacksAndMessages(null);
    synchronized (frameLock) {
      viewDestroyed = true;
      if (raw != null) raw.release();
      if (upright != null) upright.release();
      if (detector != null) detector.release();
      raw = null;
      upright = null;
      detector = null;
    }
    super.onDestroyView();
  }

  // ---- Camera thread ----

  @Override
  protected void processFrame(Bitmap image, ImageProxy imageProxy) {
    if (!openCvReady) return;
    long now = SystemClock.elapsedRealtime();
    long frameStartNs = SystemClock.elapsedRealtimeNanos();
    // Skip frames above the max processing rate to save battery.
    long minIntervalMs = 1000L / Math.max(1, activeSettings.maxFps) - 3;
    if (now - lastProcessedMs < minIntervalMs) return;
    int rotation = imageProxy.getImageInfo().getRotationDegrees();
    long sensorNs = imageProxy.getImageInfo().getTimestamp();
    Bitmap maskToShow = null;
    HsvSampler.Samples samples = null;
    boolean sampled = false;
    LineTrackingResult result;
    synchronized (frameLock) {
      // A late frame after the view is gone must not allocate new buffers.
      if (viewDestroyed) return;
      if (raw == null) raw = new Mat();
      if (upright == null) upright = new Mat();
      if (detector == null) detector = new LineDetector();
      // Reuses the same Mat buffers every frame.
      Utils.bitmapToMat(image, raw);
      Mat frame = rotateUpright(raw, rotation, upright);
      if (frame.cols() != imageWidth || frame.rows() != imageHeight) birdsEye = null;
      imageWidth = frame.cols();
      imageHeight = frame.rows();

      LineFollowerSettings s = pendingSettings.getAndSet(null);
      if (s != null) applySettings(s);
      if (resetTrackerRequested) {
        resetTrackerRequested = false;
        tracker.reset();
      }

      float[] tap = pendingTap.getAndSet(null);
      if (tap != null) {
        samples = HsvSampler.sample(frame, Math.round(tap[0]), Math.round(tap[1]));
        sampled = true;
      }

      Mat mask = detector.detect(frame);
      lineCoverage = detector.coverage();
      if (birdsEye == null) birdsEye = activeSettings.birdsEyeMapper(frame.cols(), frame.rows());
      activeSettings.roiRows(frame.rows(), roiTop, roiBottom);
      detector.findCandidates(roiTop, roiBottom, activeSettings.minContourArea, candidates);
      result = tracker.update(candidates, birdsEye, now);
      lastResult = result;

      if (showMask && now - lastMaskMs >= MASK_UPDATE_INTERVAL_MS) {
        lastMaskMs = now;
        maskToShow = maskBitmap(mask);
      }
    }
    controller.onCameraReady();
    drive(result, now, frameStartNs, sensorNs);
    lastProcessedMs = now;

    if (sampled) postToUi(samplesResult(samples));
    if (maskToShow != null) {
      Bitmap shown = maskToShow;
      postToUi(() -> binding.maskPreview.setImageBitmap(shown));
    }
    postOverlay(result);
    updateTiming(now);
  }

  private void drive(LineTrackingResult result, long now, long frameStartNs, long sensorNs) {
    double fps = avgFrameIntervalMs > 0 ? 1000.0 / avgFrameIntervalMs : SpeedLimiter.MIN_SCALE_FPS;
    double scale = SpeedLimiter.scale(fps, latencyMs);
    boolean stateChanged;
    synchronized (driveLock) {
      LineFollowerState before = controller.getState();
      if (before.isRunning() && scale == 0) {
        if (lowFpsSinceMs == 0) lowFpsSinceMs = now;
        else if (now - lowFpsSinceMs >= LOW_FPS_STOP_MS) controller.stop(StopReason.LOW_FPS);
      } else {
        lowFpsSinceMs = 0;
      }
      Control command = controller.onFrame(result, scale, now);
      LineFollowerState after = controller.getState();
      // Spinning moves the line far in the image; drop the old positions.
      if (after == LineFollowerState.PIVOTING && before != after) resetTrackerRequested = true;
      if (after.isRunning()) {
        if (limiter.shouldSend(command.getLeft(), command.getRight(), now)) {
          vehicle.setControl(command);
          lastCommand = command;
          updateLatency(frameStartNs, sensorNs);
        }
      } else if (before.isRunning()) {
        sendStop();
      }
      stateChanged = before != after;
    }
    if (stateChanged) {
      postToUi(
          () -> {
            if (!controller.getState().isRunning()) emitNetworkStatus(false);
            updateStateUi();
          });
    }
  }

  // Frame-to-command latency: camera delay (when timestamps are usable) plus processing.
  private void updateLatency(long frameStartNs, long sensorNs) {
    long sentNs = SystemClock.elapsedRealtimeNanos();
    double cameraMs = (frameStartNs - sensorNs) / 1e6;
    if (cameraMs < 0 || cameraMs > 1000) cameraMs = 0;
    double total = cameraMs + (sentNs - frameStartNs) / 1e6;
    latencyMs = latencyMs <= 0 ? total : 0.8 * latencyMs + 0.2 * total;
  }

  private Runnable samplesResult(HsvSampler.Samples samples) {
    return () -> onSamples(samples);
  }

  private void applySettings(LineFollowerSettings s) {
    activeSettings = s;
    birdsEye = null;
    detector.setMode(s.mode);
    detector.setRange(s.activeRange());
    detector.setDarkLine(s.isDarkLine());
    detector.setContrastOffset(s.contrastOffset());
    controller.applySettings(s);
  }

  private static Mat rotateUpright(Mat src, int rotation, Mat dst) {
    switch (rotation) {
      case 90:
        Core.rotate(src, dst, Core.ROTATE_90_CLOCKWISE);
        return dst;
      case 180:
        Core.rotate(src, dst, Core.ROTATE_180);
        return dst;
      case 270:
        Core.rotate(src, dst, Core.ROTATE_90_COUNTERCLOCKWISE);
        return dst;
      default:
        return src;
    }
  }

  // Two bitmaps in turn so the one on screen is not overwritten while drawn.
  private Bitmap maskBitmap(Mat mask) {
    maskIndex = 1 - maskIndex;
    Bitmap bitmap = maskBitmaps[maskIndex];
    if (bitmap == null || bitmap.getWidth() != mask.cols() || bitmap.getHeight() != mask.rows()) {
      bitmap = Bitmap.createBitmap(mask.cols(), mask.rows(), Bitmap.Config.ARGB_8888);
      maskBitmaps[maskIndex] = bitmap;
    }
    Utils.matToBitmap(mask, bitmap);
    return bitmap;
  }

  private void postOverlay(LineTrackingResult result) {
    int[] top = roiTop.clone();
    int[] bottom = roiBottom.clone();
    int width = imageWidth;
    postToUi(
        () -> {
          LineFollowerState state = controller.getState();
          String status = getString(stateLabel(state));
          if (result.detected) {
            status +=
                String.format(
                    Locale.US,
                    "  %+.0f%%  %+.0f°  %.1f",
                    result.positionPct,
                    result.angleDeg,
                    result.confidence);
          }
          binding.lineOverlay.update(
              result, previewMapper(), width, top, bottom, status, stateColor(state));
        });
  }

  private void updateTiming(long start) {
    long now = SystemClock.elapsedRealtime();
    double avgMs = processingMs.next(now - start);
    if (lastFrameTimeMs > 0) {
      long interval = start - lastFrameTimeMs;
      avgFrameIntervalMs =
          avgFrameIntervalMs <= 0 ? interval : 0.9 * avgFrameIntervalMs + 0.1 * interval;
    }
    lastFrameTimeMs = start;
    if (now - lastUiUpdateMs < UI_UPDATE_INTERVAL_MS) return;
    lastUiUpdateMs = now;
    double fps = avgFrameIntervalMs > 0 ? 1000.0 / avgFrameIntervalMs : 0;
    Control c = lastCommand;
    String text =
        String.format(
            Locale.US,
            "%dx%d  %.1f fps  %.1f ms  latency %.0f ms  line %.0f%%  L %.2f R %.2f",
            imageWidth,
            imageHeight,
            fps,
            avgMs,
            latencyMs,
            lineCoverage * 100,
            c.getLeft(),
            c.getRight());
    postToUi(() -> binding.frameInfo.setText(text));
  }

  private void postToUi(Runnable action) {
    View view = getView();
    if (view == null) return;
    view.post(
        () -> {
          if (binding != null && isAdded()) action.run();
        });
  }

  private void toast(int text) {
    Toast.makeText(requireContext(), text, Toast.LENGTH_SHORT).show();
  }

  private interface IntListener {
    void on(int value);
  }

  private static void onSelected(Spinner spinner, IntListener listener) {
    spinner.setOnItemSelectedListener(
        new AdapterView.OnItemSelectedListener() {
          @Override
          public void onItemSelected(AdapterView<?> parent, View view, int position, long id) {
            listener.on(position);
          }

          @Override
          public void onNothingSelected(AdapterView<?> parent) {}
        });
  }

  private void onProgress(SeekBar seek, IntListener listener) {
    seek.setOnSeekBarChangeListener(
        new SeekBar.OnSeekBarChangeListener() {
          @Override
          public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
            if (fromUser && !updatingUi) listener.on(progress);
          }

          @Override
          public void onStartTrackingTouch(SeekBar seekBar) {}

          @Override
          public void onStopTrackingTouch(SeekBar seekBar) {}
        });
  }
}
