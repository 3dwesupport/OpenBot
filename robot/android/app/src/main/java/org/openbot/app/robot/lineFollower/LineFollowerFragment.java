package org.openbot.app.robot.lineFollower;

import android.content.Context;
import android.content.res.Configuration;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.text.Editable;
import android.text.InputFilter;
import android.text.InputType;
import android.text.TextWatcher;
import android.util.Size;
import android.view.Gravity;
import android.view.LayoutInflater;
import android.view.View;
import android.view.ViewGroup;
import android.widget.AdapterView;
import android.widget.ArrayAdapter;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.SeekBar;
import android.widget.Spinner;
import android.widget.TextView;
import android.widget.Toast;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.appcompat.app.AlertDialog;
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
import org.openbot.app.robot.utils.Enums;
import org.openbot.app.robot.utils.MovingAverage;
import org.openbot.app.robot.vehicle.Control;
import org.opencv.android.OpenCVLoader;
import org.opencv.android.Utils;
import org.opencv.core.Core;
import org.opencv.core.Mat;
import org.opencv.imgproc.Imgproc;
import timber.log.Timber;

public class LineFollowerFragment extends CameraFragment {
  // Portrait order; CameraFragment swaps it in landscape.
  private static final Size ANALYSIS_SIZE = new Size(180, 320);
  private static final long UI_UPDATE_INTERVAL_MS = 500;
  private static final double TILT_REBUILD_DEG = 2;
  // Yellow: the pop-up always starts with it.
  private static final int[] DEFAULT_CUSTOM_RGB = {255, 255, 0};
  private static final long MASK_UPDATE_INTERVAL_MS = 200;
  private static final long WATCHDOG_INTERVAL_MS = 100;
  private static final long LOW_FPS_STOP_MS = 1000;
  // Calm speed on straights (about 60% motor power).
  private static final double BASE_SPEED = 0.3;
  // The line is traced up to this share of the picture height.
  private static final double LOOK_AHEAD_TOP = 0.2;
  // Controller drive input above this takes over.
  private static final float MANUAL_OVERRIDE_MIN = 0.05f;

  private FragmentLineFollowerBinding binding;
  private boolean openCvReady;
  private final Handler mainHandler = new Handler(Looper.getMainLooper());

  // UI thread state.
  private LineFollowerSettings settings;
  private boolean updatingUi;
  private final List<Slider> sliders = new ArrayList<>();
  private ColourAdapter colourAdapter;

  // Handed from the UI thread to the camera thread.
  private final AtomicReference<LineFollowerSettings> pendingSettings = new AtomicReference<>();
  private volatile boolean showMask;
  private volatile boolean resetTrackerRequested;
  private volatile int imageWidth;
  private volatile int imageHeight;
  private volatile long lastProcessedMs;
  private volatile double latencyMs;
  private volatile Control lastCommand = LineFollowerController.STOP;

  // State changes and motor commands run under driveLock.
  private final Object driveLock = new Object();
  private final LineFollowerController controller = new LineFollowerController(new LineSteering());
  private final MotorCommandLimiter limiter = new MotorCommandLimiter();
  private final StallBoost stallBoost = new StallBoost();
  // Gyro heading, so spins know how far the robot turned.
  private final YawTracker yaw = new YawTracker();
  // Camera tilt from gravity.
  private final TiltTracker tilt = new TiltTracker();
  private final SensorEventListener sensorListener =
      new SensorEventListener() {
        @Override
        public void onSensorChanged(SensorEvent e) {
          if (e.sensor.getType() == Sensor.TYPE_GRAVITY) {
            yaw.onGravity(e.values[0], e.values[1], e.values[2]);
            tilt.onGravity(e.values[0], e.values[1], e.values[2]);
          } else {
            yaw.onGyro(e.values[0], e.values[1], e.values[2], e.timestamp);
          }
        }

        @Override
        public void onAccuracyChanged(Sensor sensor, int accuracy) {}
      };

  // Camera thread state, guarded by frameLock.
  private final Object frameLock = new Object();
  private boolean viewDestroyed;
  private Mat raw;
  private Mat upright;
  // Small grey copies of this and the last frame, to detect motion.
  private Mat gray;
  private Mat thumb;
  private Mat lastThumb;
  private Mat thumbDiff;
  private LineDetector detector;
  private final Bitmap[] maskBitmaps = new Bitmap[2];
  private int maskIndex;
  private long lastMaskMs;
  private double lineCoverage;
  private LineFollowerSettings activeSettings = new LineFollowerSettings();
  private final LineCandidates candidates = new LineCandidates();
  private final LineTracker tracker = new LineTracker();
  private final LinePath linePath = new LinePath();
  private byte[] maskBytes;
  private BirdsEyeMapper birdsEye;
  private double birdsEyeTiltDeg;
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
    if (!openCvReady) toast(R.string.line_follower_opencv_failed);
    setupConnectionToggles();

    settings = preferencesManager.getLineFollowerSettings();
    // No speed slider: speed follows the line ahead.
    settings.baseSpeed = BASE_SPEED;
    setupDriveUi();
    setupSettingsUi();
    setupAdvancedUi();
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
    binding.cameraToggle.setOnClickListener(v -> toggleCamera());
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

  private void setupDriveUi() {
    binding.startButton.setOnClickListener(v -> startRobot());
    binding.pauseButton.setOnClickListener(v -> stopRobot(StopReason.PAUSED));
    binding.stopButton.setOnClickListener(v -> stopRobot(StopReason.USER));
    binding.speedInfo.setText(getString(R.string.speedInfo, "---,---"));

    LinearLayout drive = binding.driveContainer;
    addSlider(
        drive,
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
      toast(R.string.line_follower_camera_not_ready);
      return;
    }
    lowFpsSinceMs = 0;
    emitNetworkStatus(true);
    updateStateUi();
  }

  /** Stops on the UI thread; override leaves the motors to the controller. */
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
    stallBoost.reset();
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
  protected void processUSBData(String data) {
    if (vehicle == null || binding == null) return;
    // Measured wheel speed, as on the other screens.
    binding.speedInfo.setText(
        getString(
            R.string.speedInfo,
            String.format(
                Locale.US, "%3.0f,%3.0f", vehicle.getLeftWheelRpm(), vehicle.getRightWheelRpm())));
  }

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
          mainHandler.postDelayed(this, WATCHDOG_INTERVAL_MS);
        }
      };

  private void updateStateUi() {
    if (binding == null) return;
    LineFollowerState state = controller.getState();
    setButtonEnabled(binding.startButton, !state.isRunning());
    setButtonEnabled(binding.pauseButton, state.isRunning());
    // Switching camera mid-drive would stop the robot, so only when stopped.
    setButtonEnabled(binding.cameraToggle, !state.isRunning());
  }

  // State name, plus why it stopped; shown on the camera view.
  private String stateText(LineFollowerState state) {
    String text = getString(stateLabel(state));
    StopReason reason = controller.getStopReason();
    if ((state == LineFollowerState.STOPPED || state == LineFollowerState.ERROR)
        && reason != StopReason.NONE) {
      text += " · " + getString(reasonLabel(reason));
    }
    return text;
  }

  // Round buttons do not grey out, so fade them when disabled.
  private static void setButtonEnabled(View button, boolean enabled) {
    button.setEnabled(enabled);
    button.setAlpha(enabled ? 1f : 0.4f);
  }

  private static int stateLabel(LineFollowerState state) {
    switch (state) {
      case READY:
        return R.string.line_follower_state_ready;
      case TRACKING:
        return R.string.line_follower_state_tracking;
      case LINE_LOST:
        return R.string.line_follower_state_line_lost;
      case PIVOTING:
        return R.string.line_follower_state_pivoting;
      case CORNER_TURN:
        return R.string.line_follower_state_corner;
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
      case CORNER_TURN:
        return Color.argb(200, 239, 108, 0);
      case ERROR:
        return Color.argb(200, 198, 40, 40);
      default:
        return Color.argb(200, 69, 90, 100);
    }
  }

  private void setupSettingsUi() {
    colourAdapter = new ColourAdapter();
    binding.colourSpinner.setAdapter(colourAdapter);
    binding.colourSpinner.setSelection(settings.preset.ordinal(), false);
    onSelected(
        binding.colourSpinner,
        position -> {
          ColorPreset preset = ColorPreset.values()[position];
          if (preset == settings.preset) return;
          if (preset == ColorPreset.CUSTOM) {
            showRgbDialog();
            return;
          }
          settings.preset = preset;
          colourAdapter.notifyDataSetChanged();
          pushSettings();
        });
    // Custom again reopens the colour pop-up.
    binding.colourSpinner.setOnReselectedListener(
        position -> {
          if (position == ColorPreset.CUSTOM.ordinal()) showRgbDialog();
        });

    binding.sensitivitySeek.setProgress(settings.sensitivity);
    binding.sensitivityLabel.setText(
        getString(R.string.line_follower_sensitivity, settings.sensitivity));
    onProgress(
        binding.sensitivitySeek,
        progress -> {
          settings.sensitivity = progress;
          binding.sensitivityLabel.setText(getString(R.string.line_follower_sensitivity, progress));
          pushSettings();
        });

    binding.showMask.setOnCheckedChangeListener(
        (b, checked) -> {
          showMask = checked;
          binding.maskPreview.setVisibility(checked ? View.VISIBLE : View.GONE);
        });
  }

  private PreviewMapper previewMapper() {
    if (imageWidth == 0 || imageHeight == 0) return null;
    boolean fitStart = ImageUtils.getScreenOrientation(requireActivity()) % 180 != 90;
    boolean mirrored = lensFacing == CameraSelector.LENS_FACING_FRONT;
    return new PreviewMapper(
        binding.lineOverlay.getWidth(),
        binding.lineOverlay.getHeight(),
        imageWidth,
        imageHeight,
        fitStart,
        mirrored);
  }

  // Pop-up to pick the custom colour by picker or R, G, B (0-255).
  private void showRgbDialog() {
    Context context = requireContext();
    int pad = Math.round(16 * getResources().getDisplayMetrics().density);
    GradientDrawable swatch = new GradientDrawable();
    swatch.setCornerRadius(pad / 2f);
    swatch.setStroke(Math.max(1, pad / 16), 0x33000000);
    View preview = new View(context);
    preview.setBackground(swatch);
    ColorPickerView picker = new ColorPickerView(context);
    LinearLayout fields = new LinearLayout(context);
    EditText[] inputs = addRgbInputs(fields, pad);
    LinearLayout layout = arrangeRgbViews(preview, picker, fields, pad);
    Runnable update =
        () -> swatch.setColor(Color.rgb(rgb(inputs[0]), rgb(inputs[1]), rgb(inputs[2])));
    boolean[] fromPicker = {false};
    for (EditText input : inputs) {
      input.addTextChangedListener(
          new TextWatcher() {
            @Override
            public void beforeTextChanged(CharSequence t, int start, int count, int after) {}

            @Override
            public void onTextChanged(CharSequence t, int start, int before, int count) {}

            @Override
            public void afterTextChanged(Editable e) {
              update.run();
              if (!fromPicker[0])
                picker.setColor(Color.rgb(rgb(inputs[0]), rgb(inputs[1]), rgb(inputs[2])));
            }
          });
    }
    // Moving the picker fills the R, G, B boxes.
    picker.setOnColorChangedListener(
        color -> {
          fromPicker[0] = true;
          inputs[0].setText(String.valueOf(Color.red(color)));
          inputs[1].setText(String.valueOf(Color.green(color)));
          inputs[2].setText(String.valueOf(Color.blue(color)));
          fromPicker[0] = false;
        });
    update.run();
    picker.setColor(Color.rgb(DEFAULT_CUSTOM_RGB[0], DEFAULT_CUSTOM_RGB[1], DEFAULT_CUSTOM_RGB[2]));
    new AlertDialog.Builder(context)
        .setTitle(R.string.line_follower_custom_title)
        .setView(layout)
        .setPositiveButton(
            android.R.string.ok,
            (d, w) -> {
              settings.setCustomRgb(rgb(inputs[0]), rgb(inputs[1]), rgb(inputs[2]));
              settings.preset = ColorPreset.CUSTOM;
              colourAdapter.notifyDataSetChanged();
              pushSettings();
            })
        .setNegativeButton(android.R.string.cancel, null)
        // Cancel keeps the earlier colour.
        .setOnDismissListener(
            d -> binding.colourSpinner.setSelection(settings.preset.ordinal(), false))
        .show();
  }

  private EditText[] addRgbInputs(LinearLayout fields, int pad) {
    int[] hints = {
      R.string.line_follower_red, R.string.line_follower_green, R.string.line_follower_blue
    };
    EditText[] inputs = new EditText[3];
    for (int i = 0; i < inputs.length; i++) {
      EditText input = new EditText(fields.getContext());
      input.setInputType(InputType.TYPE_CLASS_NUMBER);
      input.setFilters(new InputFilter[] {new InputFilter.LengthFilter(3)});
      input.setHint(hints[i]);
      input.setGravity(Gravity.CENTER);
      input.setText(String.valueOf(DEFAULT_CUSTOM_RGB[i]));
      LinearLayout.LayoutParams params =
          new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1);
      params.setMargins(pad / 4, 0, pad / 4, 0);
      fields.addView(input, params);
      inputs[i] = input;
    }
    return inputs;
  }

  // Landscape puts the picker beside the rest on a short screen.
  private LinearLayout arrangeRgbViews(View preview, ColorPickerView picker, View fields, int pad) {
    Context context = requireContext();
    LinearLayout layout = new LinearLayout(context);
    layout.setPadding(pad, pad, pad, pad / 2);
    boolean landscape =
        getResources().getConfiguration().orientation == Configuration.ORIENTATION_LANDSCAPE;
    if (landscape) {
      LinearLayout side = new LinearLayout(context);
      side.setOrientation(LinearLayout.VERTICAL);
      side.setGravity(Gravity.CENTER_VERTICAL);
      side.addView(preview, fullWidth(pad * 3, 0));
      side.addView(fields, fullWidth(LinearLayout.LayoutParams.WRAP_CONTENT, pad / 2));
      int pickerWidth = Math.round(200 * getResources().getDisplayMetrics().density);
      layout.addView(
          picker,
          new LinearLayout.LayoutParams(pickerWidth, LinearLayout.LayoutParams.WRAP_CONTENT));
      LinearLayout.LayoutParams sideParams =
          new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1);
      sideParams.setMarginStart(pad);
      layout.addView(side, sideParams);
    } else {
      layout.setOrientation(LinearLayout.VERTICAL);
      layout.addView(preview, fullWidth(pad * 3, 0));
      layout.addView(picker, fullWidth(LinearLayout.LayoutParams.WRAP_CONTENT, pad / 2));
      layout.addView(fields, fullWidth(LinearLayout.LayoutParams.WRAP_CONTENT, pad / 2));
    }
    return layout;
  }

  private static LinearLayout.LayoutParams fullWidth(int height, int topMargin) {
    LinearLayout.LayoutParams params =
        new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, height);
    params.topMargin = topMargin;
    return params;
  }

  // Number from a field, kept in 0-255; empty counts as 0.
  private static int rgb(EditText input) {
    try {
      return Math.max(0, Math.min(255, Integer.parseInt(input.getText().toString())));
    } catch (NumberFormatException e) {
      return 0;
    }
  }

  // Line colour names; Custom shows a filled circle only while picked.
  private final class ColourAdapter extends ArrayAdapter<CharSequence> {
    ColourAdapter() {
      super(
          requireContext(),
          R.layout.spinner_item,
          getResources().getTextArray(R.array.line_follower_colours));
      setDropDownViewResource(android.R.layout.simple_dropdown_item_1line);
    }

    @NonNull
    @Override
    public View getView(int position, View convertView, @NonNull ViewGroup parent) {
      return withDot(super.getView(position, convertView, parent), position);
    }

    @Override
    public View getDropDownView(int position, View convertView, @NonNull ViewGroup parent) {
      return withDot(super.getDropDownView(position, convertView, parent), position);
    }

    private View withDot(View view, int position) {
      TextView text = (TextView) view;
      GradientDrawable dot = null;
      if (position == ColorPreset.CUSTOM.ordinal() && settings.preset == ColorPreset.CUSTOM) {
        float density = getResources().getDisplayMetrics().density;
        int size = Math.round(14 * density);
        dot = new GradientDrawable();
        dot.setShape(GradientDrawable.OVAL);
        dot.setColor(Color.rgb(settings.red(), settings.green(), settings.blue()));
        // Thin grey ring so a white circle still shows.
        dot.setStroke(Math.max(1, Math.round(density)), Color.GRAY);
        dot.setSize(size, size);
        text.setCompoundDrawablePadding(Math.round(8 * density));
      }
      text.setCompoundDrawablesRelativeWithIntrinsicBounds(dot, null, null, null);
      return text;
    }
  }

  private void setupAdvancedUi() {
    binding.advancedToggle.setOnCheckedChangeListener(
        (b, checked) ->
            binding.advancedContainer.setVisibility(checked ? View.VISIBLE : View.GONE));

    LinearLayout c = binding.advancedSliders;
    addSlider(
        c,
        0.1,
        1,
        18,
        () -> settings.maxCorrection,
        v -> settings.maxCorrection = v,
        v -> getString(R.string.line_follower_max_correction, v));
    addSlider(
        c,
        -1,
        0.5,
        30,
        () -> settings.minSpeed,
        v -> settings.minSpeed = Math.min(v, settings.maxSpeed),
        v -> getString(R.string.line_follower_min_speed, v));
    addSlider(
        c,
        0,
        1,
        50,
        () -> settings.kD,
        v -> settings.kD = v,
        v -> getString(R.string.line_follower_damping, v));

    // Also resets values with no control on screen.
    binding.resetAdvancedButton.setOnClickListener(
        v -> {
          LineFollowerSettings d = new LineFollowerSettings();
          settings.kAngle = d.kAngle;
          settings.kPos = d.kPos;
          settings.kD = d.kD;
          settings.baseSpeed = BASE_SPEED;
          settings.steeringGain = d.steeringGain;
          settings.maxCorrection = d.maxCorrection;
          settings.minSpeed = d.minSpeed;
          settings.maxSpeed = d.maxSpeed;
          settings.maxFps = d.maxFps;
          settings.minContourArea = d.minContourArea;
          settings.roiCentersPct = d.roiCentersPct.clone();
          settings.roiHeightPct = d.roiHeightPct;
          settings.sensitivity = d.sensitivity;
          binding.sensitivitySeek.setProgress(d.sensitivity);
          binding.sensitivityLabel.setText(
              getString(R.string.line_follower_sensitivity, d.sensitivity));
          refreshSliders();
          pushSettings();
        });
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

  /** A labelled SeekBar over a value range; changes apply live. */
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
  }

  private void addSlider(
      LinearLayout container,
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
    // Every change is kept at once; no Save button.
    preferencesManager.setLineFollowerSettings(settings);
  }

  @Override
  public void onResume() {
    super.onResume();
    // Commands are real motor power: no Slow / Normal / Fast scaling.
    vehicle.setSpeedMultiplier(Enums.SpeedMode.FAST.getValue());
    SensorManager sensors =
        (SensorManager) requireContext().getSystemService(Context.SENSOR_SERVICE);
    if (sensors != null) {
      Sensor gravity = sensors.getDefaultSensor(Sensor.TYPE_GRAVITY);
      Sensor gyro = sensors.getDefaultSensor(Sensor.TYPE_GYROSCOPE);
      if (gravity != null) {
        sensors.registerListener(sensorListener, gravity, SensorManager.SENSOR_DELAY_GAME);
      }
      if (gyro != null) {
        sensors.registerListener(sensorListener, gyro, SensorManager.SENSOR_DELAY_GAME);
      }
    }
    binding.bleToggle.setChecked(vehicle.bleConnected());
    mainHandler.removeCallbacks(watchdog);
    mainHandler.post(watchdog);
  }

  @Override
  public void onPause() {
    mainHandler.removeCallbacks(watchdog);
    SensorManager sensors =
        (SensorManager) requireContext().getSystemService(Context.SENSOR_SERVICE);
    if (sensors != null) sensors.unregisterListener(sensorListener);
    // Safety: no motor command survives leaving the screen.
    if (controller.getState().isRunning()) {
      stopRobot(StopReason.PAUSED);
    } else {
      synchronized (driveLock) {
        sendStop();
      }
    }
    // Give the other screens back the user's speed mode.
    Enums.SpeedMode saved = Enums.SpeedMode.getByID(preferencesManager.getSpeedMode());
    vehicle.setSpeedMultiplier((saved != null ? saved : Enums.SpeedMode.NORMAL).getValue());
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
      for (Mat m : new Mat[] {gray, thumb, lastThumb, thumbDiff}) if (m != null) m.release();
      raw = null;
      upright = null;
      detector = null;
      gray = null;
      thumb = null;
      lastThumb = null;
      thumbDiff = null;
    }
    super.onDestroyView();
  }

  @Override
  protected void processFrame(Bitmap image, ImageProxy imageProxy) {
    if (!openCvReady) return;
    long now = SystemClock.elapsedRealtime();
    long frameStartNs = SystemClock.elapsedRealtimeNanos();
    // Skip frames above the max rate to save battery.
    long minIntervalMs = 1000L / Math.max(1, activeSettings.maxFps) - 3;
    if (now - lastProcessedMs < minIntervalMs) return;
    int rotation = imageProxy.getImageInfo().getRotationDegrees();
    long sensorNs = imageProxy.getImageInfo().getTimestamp();
    Bitmap maskToShow = null;
    LineTrackingResult result;
    double motion;
    synchronized (frameLock) {
      // A late frame after the view is gone must not allocate.
      if (viewDestroyed) return;
      if (raw == null) raw = new Mat();
      if (upright == null) upright = new Mat();
      if (detector == null) detector = new LineDetector();
      // Mat buffers are reused every frame.
      Utils.bitmapToMat(image, raw);
      Mat frame = rotateUpright(raw, rotation, upright);
      if (frame.cols() != imageWidth || frame.rows() != imageHeight) birdsEye = null;
      imageWidth = frame.cols();
      imageHeight = frame.rows();
      motion = pictureMotion(frame);

      LineFollowerSettings s = pendingSettings.getAndSet(null);
      if (s != null) applySettings(s);
      if (resetTrackerRequested) {
        resetTrackerRequested = false;
        tracker.reset();
      }

      Mat mask = detector.detect(frame);
      lineCoverage = detector.coverage();
      updateBirdsEye(frame.cols(), frame.rows());
      activeSettings.roiRows(frame.rows(), roiTop, roiBottom);
      detector.findCandidates(roiTop, roiBottom, activeSettings.minContourArea, candidates);
      int pixels = (int) mask.total();
      if (maskBytes == null || maskBytes.length != pixels) maskBytes = new byte[pixels];
      mask.get(0, 0, maskBytes);
      int lookAheadTop = (int) (LOOK_AHEAD_TOP * mask.rows());
      linePath.set(maskBytes, mask.cols(), mask.rows(), lookAheadTop, roiBottom[0]);
      result = tracker.update(candidates, linePath, birdsEye, now);
      lastResult = result;

      if (showMask && now - lastMaskMs >= MASK_UPDATE_INTERVAL_MS) {
        lastMaskMs = now;
        maskToShow = maskBitmap(mask);
      }
    }
    controller.onCameraReady();
    drive(result, motion, now, frameStartNs, sensorNs);
    lastProcessedMs = now;

    if (maskToShow != null) {
      Bitmap shown = maskToShow;
      postToUi(() -> binding.maskPreview.setImageBitmap(shown));
    }
    postOverlay(result);
    updateTiming(now);
  }

  // Mean grey change per pixel; NaN on the first frame. Holds frameLock.
  private double pictureMotion(Mat frame) {
    if (gray == null) {
      gray = new Mat();
      thumb = new Mat();
      lastThumb = new Mat();
      thumbDiff = new Mat();
    }
    Imgproc.cvtColor(frame, gray, Imgproc.COLOR_RGBA2GRAY);
    Imgproc.resize(
        gray,
        thumb,
        new org.opencv.core.Size(frame.cols() / 4.0, frame.rows() / 4.0),
        0,
        0,
        Imgproc.INTER_AREA);
    double motion = Double.NaN;
    if (!lastThumb.empty() && lastThumb.size().equals(thumb.size())) {
      Core.absdiff(thumb, lastThumb, thumbDiff);
      motion = Core.mean(thumbDiff).val[0];
    }
    thumb.copyTo(lastThumb);
    return motion;
  }

  private void drive(
      LineTrackingResult result, double motion, long now, long frameStartNs, long sensorNs) {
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
      // Driving but the picture did not move: add power.
      boolean driving = before.isRunning() && !isStill(lastCommand);
      double boost = stallBoost.update(driving, motion, now);
      controller.setHeading(yaw.headingDeg());
      Control next = controller.onFrame(result, scale, now);
      // Lift weak commands so wheels turn; spins use fixed power.
      boolean spinning = controller.isSpinning();
      double extra =
          spinning ? Math.max(boost, MotorPower.spinRamp(controller.spinMs(now))) : boost;
      Control command = MotorPower.compensate(next, vehicle.getSpeedMultiplier(), extra, spinning);
      LineFollowerState after = controller.getState();
      // Spinning moves the line far; drop old positions.
      boolean turning =
          after == LineFollowerState.PIVOTING || after == LineFollowerState.CORNER_TURN;
      if (turning && before != after) resetTrackerRequested = true;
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

  private static boolean isStill(Control c) {
    return c.getLeft() == 0 && c.getRight() == 0;
  }

  // Frame-to-command latency: camera delay (if known) plus processing.
  private void updateLatency(long frameStartNs, long sensorNs) {
    long sentNs = SystemClock.elapsedRealtimeNanos();
    double cameraMs = (frameStartNs - sensorNs) / 1e6;
    if (cameraMs < 0 || cameraMs > 1000) cameraMs = 0;
    double total = cameraMs + (sentNs - frameStartNs) / 1e6;
    latencyMs = latencyMs <= 0 ? total : 0.8 * latencyMs + 0.2 * total;
  }

  // Floor mapping follows the tilt; rebuilt only after a big change.
  private void updateBirdsEye(int width, int height) {
    double tiltDeg = tilt.tiltDeg(lensFacing == CameraSelector.LENS_FACING_FRONT);
    if (birdsEye != null && Math.abs(tiltDeg - birdsEyeTiltDeg) < TILT_REBUILD_DEG) return;
    birdsEye = new BirdsEyeMapper(width, height, BirdsEyeMapper.DEFAULT_HFOV_DEG, tiltDeg);
    birdsEyeTiltDeg = tiltDeg;
  }

  private void applySettings(LineFollowerSettings s) {
    activeSettings = s;
    detector.setRange(s.activeRange());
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

  // Two bitmaps in turn, so the shown one is not overwritten.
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
          String status = stateText(state);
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
    String speed = String.format(Locale.US, "%.0f fps  %.0f ms", fps, avgMs);
    String resolution = String.format(Locale.US, "%dx%d", imageWidth, imageHeight);
    double latency = latencyMs;
    double coveragePct = lineCoverage * 100;
    // Left and right wheel command, as on other screens; stars if not connected.
    String control =
        isConnected()
            ? String.format(Locale.US, "%.0f,%.0f", vehicle.getLeftSpeed(), vehicle.getRightSpeed())
            : null;
    postToUi(
        () -> {
          binding.inferenceInfo.setText(speed);
          binding.inputResolution.setText(resolution);
          binding.signalInfo.setText(
              getString(R.string.line_follower_signal, latency, coveragePct));
          binding.controlInfo.setText(control != null ? control : getString(R.string.control_info));
        });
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
