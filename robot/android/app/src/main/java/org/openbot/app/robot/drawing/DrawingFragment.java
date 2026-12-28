package org.openbot.app.robot.drawing;

import android.annotation.SuppressLint;
import android.graphics.Typeface;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.os.SystemClock;
import android.text.SpannableString;
import android.text.Spanned;
import android.text.style.ForegroundColorSpan;
import android.text.style.RelativeSizeSpan;
import android.text.style.StyleSpan;
import android.view.LayoutInflater;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.SeekBar;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.annotation.IdRes;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.StringRes;
import androidx.core.content.ContextCompat;
import androidx.navigation.Navigation;
import com.google.ar.core.Pose;
import com.google.ar.core.TrackingFailureReason;
import com.google.ar.core.exceptions.CameraNotAvailableException;
import com.google.ar.core.exceptions.UnavailableException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import org.openbot.app.robot.R;
import org.openbot.app.robot.common.ControlsFragment;
import org.openbot.app.robot.databinding.FragmentDrawingBinding;
import org.openbot.app.robot.pointGoalNavigation.ArCore;
import org.openbot.app.robot.pointGoalNavigation.ArCoreListener;
import org.openbot.app.robot.pointGoalNavigation.CameraIntrinsics;
import org.openbot.app.robot.pointGoalNavigation.ImageFrame;
import org.openbot.app.robot.pointGoalNavigation.NavigationPoses;
import org.openbot.app.robot.pointGoalNavigation.PermissionDialogFragment;
import org.openbot.app.robot.utils.Constants;
import org.openbot.app.robot.utils.Enums;
import org.openbot.app.robot.utils.PermissionUtils;
import org.openbot.app.robot.vehicle.Control;
import org.openbot.app.robot.vehicle.Vehicle;
import timber.log.Timber;

/**
 * The user draws a line on a grid and the robot drives it on the floor. The robot's position comes
 * from ARCore, like in point goal navigation.
 */
public class DrawingFragment extends ControlsFragment implements ArCoreListener {

  private static final String STATE_STROKE = "stroke";

  // The slider goes from 40 to 75 % in steps of 5. Less doesn't move the robot, and more isn't
  // possible in the normal speed mode.
  private static final int MIN_SPEED_PERCENT = 40;
  private static final int SPEED_STEP_PERCENT = 5;

  private static final float FULL_MOTOR_COMMAND = 255f;
  private static final int SPEED_MULTIPLIER = Enums.SpeedMode.NORMAL.getValue();

  // ARCore calls back every frame (~33 ms); this long without one means the app is stuck.
  private static final long WATCHDOG_TIMEOUT_MS = 700;
  private static final long WATCHDOG_CHECK_MS = 200;
  // Driving on frames that waited this long in the main-thread queue would be late anyway.
  private static final long MAX_FRAME_AGE_MS = 100;
  // The robot waits this long for the camera to find its position again.
  private static final long MAX_TRACKING_LOSS_MS = 2000;
  // Resend the stop once in case the first command got lost over Bluetooth.
  private static final long STOP_RESEND_MS = 100;

  private FragmentDrawingBinding binding;
  private Handler handlerMain;
  private ArCore arCore;
  private HandlerThread watchdogThread;
  private Handler watchdogHandler;
  private boolean isPermissionRequested = false;

  /** Keeps the drawing while another screen, such as the Bluetooth one, is open. */
  @Nullable private Bundle savedDrawing;

  private List<PathPoint> plannedPath = Collections.emptyList();
  // Where the robot faces at the start, in radians to the right of up on the drawing.
  private float startHeading = 0f;
  // False while the status shows a message.
  private boolean isLengthShown = false;
  private PathFollower pathFollower;
  private JumpFilter jumpFilter;
  private boolean isTracking = false;
  // When the position was lost during this run, or 0.
  private long trackingLostMs = 0;
  // The speed mode chosen on another screen, to go back to after the run.
  @Nullable private Integer savedSpeedMultiplier;
  // Frames captured before this may still carry the previous run's start pose.
  private long runStartedNs;
  // Read by the watchdog thread.
  private volatile boolean isRunning = false;
  private volatile long lastUpdateMs = 0;

  @Override
  public void onCreate(Bundle savedInstanceState) {
    super.onCreate(savedInstanceState);

    watchdogThread = new HandlerThread("DrawingWatchdog");
    watchdogThread.start();
    watchdogHandler = new Handler(watchdogThread.getLooper());
  }

  @Override
  public View onCreateView(
      @NonNull LayoutInflater inflater, ViewGroup container, Bundle savedInstanceState) {
    binding = FragmentDrawingBinding.inflate(inflater, container, false);
    return binding.getRoot();
  }

  @Override
  public void onViewCreated(@NonNull View view, @Nullable Bundle savedInstanceState) {
    super.onViewCreated(view, savedInstanceState);

    handlerMain = new Handler(Looper.getMainLooper());
    arCore = new ArCore(requireContext(), binding.surfaceView, handlerMain);

    binding.undo.setOnClickListener(v -> binding.drawingView.undo());
    binding.redo.setOnClickListener(v -> binding.drawingView.redo());
    binding.clear.setOnClickListener(v -> binding.drawingView.clear());
    binding.start.setOnClickListener(v -> startDriving());
    binding.back.setOnClickListener(v -> requireActivity().onBackPressed());
    setupStopButton();
    setupConnectionIcons();
    setupSpeedSlider();

    Bundle saved = savedInstanceState != null ? savedInstanceState : savedDrawing;
    if (saved != null) restoreDrawing(saved);
    binding.sizes.setSizeM(preferencesManager.getDrawingSize());
    binding.sizes.setOnSizeChangedListener(this::onSizeChanged);
    binding.sizes.setOnTurnedListener(this::onSizeWheelTurned);
    binding.drawingView.setOnDrawingChangedListener(this::planPath);
    planPath();
  }

  // Stop on finger down, and consume the whole touch so it can't reach the drawing underneath.
  @SuppressLint("ClickableViewAccessibility")
  private void setupStopButton() {
    binding.stop.setOnTouchListener(
        (v, event) -> {
          if (event.getActionMasked() == MotionEvent.ACTION_DOWN) {
            stopByUser();
          } else if (event.getActionMasked() == MotionEvent.ACTION_UP) {
            v.performClick();
          }
          return true;
        });
    // For accessibility services, which click instead of touching.
    binding.stop.setOnClickListener(v -> stopByUser());
  }

  private void setupSpeedSlider() {
    int savedSteps = preferencesManager.getDrawingSpeed() - MIN_SPEED_PERCENT;
    binding.speed.setProgress(savedSteps / SPEED_STEP_PERCENT);
    binding.speed.setOnSeekBarChangeListener(
        new SeekBar.OnSeekBarChangeListener() {
          @Override
          public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
            preferencesManager.setDrawingSpeed(getSpeedPercent());
            showSpeed();
          }

          @Override
          public void onStartTrackingTouch(SeekBar seekBar) {}

          @Override
          public void onStopTrackingTouch(SeekBar seekBar) {}
        });
    showSpeed();
  }

  private int getSpeedPercent() {
    return MIN_SPEED_PERCENT + SPEED_STEP_PERCENT * binding.speed.getProgress();
  }

  private void showSpeed() {
    binding.speedLabel.setText(getString(R.string.drawing_speed_percent, getSpeedPercent()));
  }

  /** The same icons as on the other driving screens. */
  private void setupConnectionIcons() {
    mViewModel.getUsbStatus().observe(getViewLifecycleOwner(), status -> showConnection());
    binding.usbToggle.setOnClickListener(v -> openConnectionScreen(R.id.open_usb_fragment));
    binding.bleToggle.setOnClickListener(v -> openConnectionScreen(R.id.open_bluetooth_fragment));
  }

  private void openConnectionScreen(@IdRes int destination) {
    // The tap toggled the icon, but the connection hasn't changed.
    showConnection();
    Navigation.findNavController(requireView()).navigate(destination);
  }

  private void showConnection() {
    if (vehicle == null || binding == null) return;
    boolean isUsb = isUsbSelected();
    show(binding.usbToggle, isUsb);
    show(binding.bleToggle, !isUsb);
    binding.usbToggle.setChecked(isUsb && isConnected());
    binding.bleToggle.setChecked(!isUsb && isConnected());
    // The robot answers with its type, which decides how it steers.
    if (isConnected() && !isRunning) vehicle.requestVehicleConfig();
  }

  private boolean isUsbSelected() {
    return "USB".equals(vehicle.getConnectionType());
  }

  private boolean isConnected() {
    if (vehicle == null) return false;
    return isUsbSelected() ? vehicle.isUsbConnected() : vehicle.bleConnected();
  }

  private void onSizeChanged() {
    preferencesManager.setDrawingSize(binding.sizes.getSizeM());
    planPath();
  }

  // The grid zooms and the length counts with the size wheel.
  private void onSizeWheelTurned() {
    // The wheel may still turn while the screen closes.
    if (binding == null) return;
    binding.drawingView.setGridSize(binding.sizes.getPosition());
    if (isLengthShown) updateLineLength();
  }

  private void planPath() {
    int areaSize = binding.sizes.getSizeM();
    binding.drawingView.setAreaSize(areaSize);
    binding.drawingView.setGridSize(binding.sizes.getPosition());
    // The line is in fractions of the grid, so one unit is the whole area.
    List<PathPoint> stroke = binding.drawingView.getStroke();
    plannedPath = PathPlanner.plan(stroke, areaSize);
    startHeading = PathPlanner.startHeading(stroke, areaSize);
    if (!binding.drawingView.hasStroke()) {
      showStatus(R.string.drawing_hint);
    } else if (plannedPath.isEmpty()) {
      showStatus(R.string.drawing_too_short);
    } else {
      showLineLength();
    }
    showButtons();
  }

  // Rotating the phone, for example to mount it on the robot, recreates this screen.
  @Override
  public void onSaveInstanceState(@NonNull Bundle outState) {
    super.onSaveInstanceState(outState);
    if (binding != null) {
      saveDrawing(outState);
    } else if (savedDrawing != null) {
      outState.putAll(savedDrawing);
    }
  }

  private void saveDrawing(Bundle outState) {
    List<PathPoint> stroke = binding.drawingView.getStroke();
    float[] coordinates = new float[2 * stroke.size()];
    for (int i = 0; i < stroke.size(); i++) {
      coordinates[2 * i] = stroke.get(i).x;
      coordinates[2 * i + 1] = stroke.get(i).y;
    }
    outState.putFloatArray(STATE_STROKE, coordinates);
  }

  private void restoreDrawing(Bundle saved) {
    float[] coordinates = saved.getFloatArray(STATE_STROKE);
    if (coordinates == null) return;
    List<PathPoint> stroke = new ArrayList<>();
    for (int i = 0; i + 1 < coordinates.length; i += 2) {
      stroke.add(new PathPoint(coordinates[i], coordinates[i + 1]));
    }
    binding.drawingView.setStroke(stroke);
  }

  private void startDriving() {
    if (isRunning || plannedPath.isEmpty()) return;
    showConnection();
    if (!isConnected()) {
      showStatus(R.string.drawing_not_connected);
      return;
    }
    if (!isTracking) {
      showStatus(R.string.drawing_not_tracking);
      return;
    }

    pathFollower = new PathFollower(plannedPath, getSpeedPercent() / 100f);
    pathFollower.setCarSteering("RC_CAR".equals(vehicle.getVehicleType()));
    jumpFilter = new JumpFilter();
    arCore.setStartAnchorAtCurrentPose();
    runStartedNs = SystemClock.elapsedRealtimeNanos();
    binding.drawingView.clearTrail();
    binding.drawingView.setDrawingEnabled(false);
    trackingLostMs = 0;
    // The slow mode of another screen would leave too little power to turn.
    savedSpeedMultiplier = vehicle.getSpeedMultiplier();
    vehicle.setSpeedMultiplier(SPEED_MULTIPLIER);
    lastUpdateMs = SystemClock.elapsedRealtime();
    isRunning = true;
    showStatus(R.string.drawing_driving);
    showButtons();
    watchdogHandler.postDelayed(watchdog, WATCHDOG_CHECK_MS);
  }

  private void stopByUser() {
    if (!isRunning) return;
    Timber.d("drawing: stopped by user");
    stop();
    showLineLength();
  }

  private void finishRun(@StringRes int message) {
    stop();
    showStatus(message);
  }

  /** Stops the motors first, then tidies up the screen. */
  private void stop() {
    isRunning = false;
    if (vehicle != null) {
      vehicle.stopBot();
      Vehicle stoppedVehicle = vehicle;
      handlerMain.postDelayed(
          () -> {
            if (!isRunning) stoppedVehicle.stopBot();
          },
          STOP_RESEND_MS);
      restoreSpeedMode();
    }
    watchdogHandler.removeCallbacks(watchdog);
    arCore.detachAnchors();
    if (binding != null) {
      binding.drawingView.setDrawingEnabled(true);
      showButtons();
    }
  }

  private void restoreSpeedMode() {
    if (savedSpeedMultiplier == null) return;
    vehicle.setSpeedMultiplier(savedSpeedMultiplier);
    savedSpeedMultiplier = null;
  }

  @Override
  public void onArCoreUpdate(
      NavigationPoses navigationPoses,
      ImageFrame rgb,
      CameraIntrinsics cameraIntrinsics,
      long timestamp) {
    isTracking = true;
    if (!isRunning || timestamp < runStartedNs) return;

    long frameAgeMs = (SystemClock.elapsedRealtimeNanos() - timestamp) / 1_000_000;
    if (frameAgeMs > MAX_FRAME_AGE_MS) {
      Timber.d("drawing: dropping frame that is %d ms old", frameAgeMs);
      return;
    }

    Pose startPose = navigationPoses.getReferencePose();
    Pose currentPose = navigationPoses.getCurrentPose();
    if (startPose == null || currentPose == null) return;
    if (trackingLostMs != 0) {
      trackingLostMs = 0;
      pathFollower.resume();
      jumpFilter.resume();
    }
    driveAlongPath(startPose, currentPose, timestamp);
  }

  private void driveAlongPath(Pose startPose, Pose currentPose, long timestamp) {
    StartFrame startFrame = new StartFrame(startPose, startHeading);
    PathPoint position = jumpFilter.filter(startFrame.positionOf(currentPose), timestamp);
    float heading = startFrame.headingOf(currentPose);

    Control control = pathFollower.update(position.x, position.y, heading);
    binding.drawingView.setRobot(position.x, position.y, heading);
    switch (pathFollower.getStatus()) {
      case FOLLOWING:
        vehicle.setControl(scaleToSpeedMode(control));
        lastUpdateMs = SystemClock.elapsedRealtime();
        break;
      case FINISHED:
        finishRun(R.string.drawing_finished);
        break;
      case OFF_COURSE:
        finishRun(R.string.drawing_off_course);
        break;
      case STUCK:
        finishRun(R.string.drawing_stuck);
        break;
    }
  }

  /** The vehicle multiplies controls by its speed mode (128 to 255); undo that. */
  private Control scaleToSpeedMode(Control control) {
    float scale = FULL_MOTOR_COMMAND / SPEED_MULTIPLIER;
    return new Control(control.getLeft() * scale, control.getRight() * scale);
  }

  @Override
  public void onArCoreTrackingFailure(long timestamp, TrackingFailureReason reason) {
    isTracking = false;
    lastUpdateMs = SystemClock.elapsedRealtime();
    if (!isRunning) return;

    // Without a position the robot must not drive, but a fast turn often loses it only briefly.
    vehicle.stopBot();
    if (trackingLostMs == 0) trackingLostMs = lastUpdateMs;
    boolean canRecover =
        reason != TrackingFailureReason.CAMERA_UNAVAILABLE
            && reason != TrackingFailureReason.BAD_STATE;
    if (!canRecover || lastUpdateMs - trackingLostMs > MAX_TRACKING_LOSS_MS) {
      finishRun(R.string.tracking_lost);
    }
  }

  @Override
  public void onArCoreSessionPaused(long timestamp) {
    isTracking = false;
    if (isRunning) finishRun(R.string.ar_core_session_paused);
  }

  /**
   * Runs on its own thread, so it still works when the main thread or ARCore hangs: if frames stop
   * arriving while driving, the robot is stopped instead of driving on with its last command.
   */
  private final Runnable watchdog =
      new Runnable() {
        @Override
        public void run() {
          if (!isRunning) return;
          long silentMs = SystemClock.elapsedRealtime() - lastUpdateMs;
          if (silentMs > WATCHDOG_TIMEOUT_MS) {
            Timber.w("drawing: no update for %d ms, stopping robot", silentMs);
            if (vehicle != null) vehicle.stopBot();
            isRunning = false;
            handlerMain.post(
                () -> {
                  if (binding == null || !isAdded()) return;
                  finishRun(R.string.point_goal_watchdog);
                });
            return;
          }
          watchdogHandler.postDelayed(this, WATCHDOG_CHECK_MS);
        }
      };

  private void showStatus(@StringRes int message) {
    isLengthShown = false;
    binding.status.setContentDescription(null);
    binding.status.setText(message);
  }

  private void showLineLength() {
    isLengthShown = true;
    // Screen readers can't tell where the arrow points.
    String line = getString(R.string.drawing_line, getLengthText(1f));
    binding.status.setContentDescription(line + ". " + getString(R.string.drawing_ready));
    updateLineLength();
  }

  private void updateLineLength() {
    String length = getLengthText(binding.sizes.getPosition() / binding.sizes.getSizeM());
    String line = getString(R.string.drawing_line, length);
    SpannableString text = new SpannableString(line);
    int start = line.indexOf(length);
    int end = start + length.length();
    int color = ContextCompat.getColor(requireContext(), R.color.black_text);
    text.setSpan(new StyleSpan(Typeface.BOLD), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
    text.setSpan(new RelativeSizeSpan(1.4f), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
    text.setSpan(new ForegroundColorSpan(color), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
    binding.status.setText(text);
  }

  private String getLengthText(float scale) {
    return getString(R.string.drawing_length, scale * PathPlanner.drivingLength(plannedPath));
  }

  private void showButtons() {
    binding.undo.setEnabled(!isRunning && binding.drawingView.canUndo());
    binding.redo.setEnabled(!isRunning && binding.drawingView.canRedo());
    binding.clear.setEnabled(!isRunning && binding.drawingView.hasStroke());
    binding.sizes.setEnabled(!isRunning);
    binding.speed.setEnabled(!isRunning);
    binding.start.setEnabled(!plannedPath.isEmpty());
    show(binding.start, !isRunning);
    show(binding.stop, isRunning);
  }

  private static void show(View view, boolean isVisible) {
    view.setVisibility(isVisible ? View.VISIBLE : View.GONE);
  }

  @Override
  public void onStart() {
    super.onStart();
    arCore.setArCoreListener(this);
  }

  @Override
  public void onStop() {
    super.onStop();
    arCore.removeArCoreListener();
  }

  @Override
  public void onResume() {
    super.onResume();
    showConnection();
    resume();
  }

  @Override
  public void onPause() {
    super.onPause();

    // Leaving the screen must never leave the robot driving.
    if (isRunning) stop();
    // The watchdog may have ended the run already.
    restoreSpeedMode();
    isTracking = false;
    arCore.pause();
  }

  @Override
  public void onDestroyView() {
    super.onDestroyView();
    savedDrawing = new Bundle();
    saveDrawing(savedDrawing);
    binding = null;
    // Coming back creates a new one, and only one can use the camera.
    arCore.closeSession();
  }

  @Override
  public void onDestroy() {
    super.onDestroy();
    watchdogThread.quitSafely();
  }

  private void resume() {
    if (!PermissionUtils.hasCameraPermission(requireActivity())) {
      requestCameraPermission();
    } else if (PermissionUtils.shouldShowRational(requireActivity(), Constants.PERMISSION_CAMERA)) {
      PermissionUtils.showCameraPermissionsPreviewToast(requireActivity());
    } else {
      startArCore();
    }
  }

  private void requestCameraPermission() {
    if (!isPermissionRequested) {
      requestPermissionLauncherCamera.launch(Constants.PERMISSION_CAMERA);
      isPermissionRequested = true;
    } else {
      showPermissionDialog();
    }
  }

  private final ActivityResultLauncher<String> requestPermissionLauncherCamera =
      registerForActivityResult(
          new ActivityResultContracts.RequestPermission(),
          isGranted -> {
            // If not resumed yet, onResume starts ARCore.
            if (isGranted) {
              if (isResumed()) startArCore();
            } else {
              showPermissionDialog();
            }
          });

  private void startArCore() {
    try {
      arCore.resume();
    } catch (SecurityException e) {
      Timber.w(e, "drawing: camera permission missing");
      showPermissionDialog();
    } catch (UnavailableException | CameraNotAvailableException e) {
      Timber.e(e, "drawing: ARCore is not available");
      showStatus(R.string.point_goal_arcore_failure);
    }
  }

  private void showPermissionDialog() {
    if (getChildFragmentManager().findFragmentByTag(PermissionDialogFragment.TAG) == null) {
      PermissionDialogFragment dialog = new PermissionDialogFragment();
      dialog.setCancelable(false);
      dialog.show(getChildFragmentManager(), PermissionDialogFragment.TAG);
    }

    getChildFragmentManager()
        .setFragmentResultListener(
            PermissionDialogFragment.TAG,
            getViewLifecycleOwner(),
            (requestKey, result) -> {
              String choice = result.getString("choice");
              if ("settings".equals(choice)) {
                PermissionUtils.startInstalledAppDetailsActivity(requireActivity());
              } else if ("retry".equals(choice)) {
                isPermissionRequested = false;
                resume();
              } else {
                requireActivity().onBackPressed();
              }
            });
  }

  @Override
  protected void processControllerKeyData(String command) {}

  @Override
  protected void processUSBData(String data) {}
}
