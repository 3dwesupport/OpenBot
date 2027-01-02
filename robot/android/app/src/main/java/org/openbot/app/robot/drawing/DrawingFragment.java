package org.openbot.app.robot.drawing;

import android.annotation.SuppressLint;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.os.SystemClock;
import android.view.LayoutInflater;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.AdapterView;
import android.widget.ArrayAdapter;
import android.widget.Spinner;
import android.widget.Toast;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.annotation.IdRes;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.StringRes;
import androidx.navigation.Navigation;
import com.google.ar.core.Pose;
import com.google.ar.core.TrackingFailureReason;
import com.google.ar.core.exceptions.CameraNotAvailableException;
import com.google.ar.core.exceptions.UnavailableException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.function.IntConsumer;
import org.openbot.app.robot.R;
import org.openbot.app.robot.common.ControlsFragment;
import org.openbot.app.robot.databinding.FragmentDrawingBinding;
import org.openbot.app.robot.env.WebRtcServer;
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

  private static final int MAX_SIZE_M = 5;

  private static final float FULL_MOTOR_COMMAND = 255f;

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
  private PathFollower pathFollower;
  private JumpFilter jumpFilter;
  private boolean isTracking = false;
  // When the position was lost during this run, or 0.
  private long trackingLostMs = 0;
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
    binding.back.setOnClickListener(v -> requireActivity().onBackPressed());
    setupAutoSwitch();
    setupConnectionIcons();
    // The drawing needs the camera, so the phone controller must not open it for video.
    WebRtcServer.setLocalPreviewActive(this, true, () -> false);
    setupControllerButtons();

    Bundle saved = savedInstanceState != null ? savedInstanceState : savedDrawing;
    if (saved != null) restoreDrawing(saved);
    binding.drawingView.setOnDrawingChangedListener(this::planPath);
    setupSizes();
    setupShapes();
    planPath();
  }

  private void setupSizes() {
    String[] sizes = new String[MAX_SIZE_M];
    for (int i = 0; i < sizes.length; i++) sizes[i] = getString(R.string.drawing_size, i + 1);
    setupList(
        binding.sizes,
        sizes,
        position -> {
          int size = position + 1;
          if (size == preferencesManager.getDrawingSize()) return;
          preferencesManager.setDrawingSize(size);
          planPath();
        });
    binding.sizes.setSelection(preferencesManager.getDrawingSize() - 1);
  }

  private void setupShapes() {
    setupList(
        binding.shapes,
        getResources().getStringArray(R.array.drawing_shapes),
        position -> {
          // Also called when the list only follows the drawing.
          if (position == getShapePosition()) return;
          if (position == 0) {
            binding.drawingView.clear();
          } else {
            binding.drawingView.replaceStroke(DrawingShape.values()[position - 1].stroke);
          }
        });
  }

  private void setupList(Spinner list, String[] items, IntConsumer onSelected) {
    ArrayAdapter<String> adapter =
        new ArrayAdapter<>(requireContext(), R.layout.drawing_list_item, items);
    adapter.setDropDownViewResource(android.R.layout.simple_dropdown_item_1line);
    list.setAdapter(adapter);
    list.setOnItemSelectedListener(
        new AdapterView.OnItemSelectedListener() {
          @Override
          public void onItemSelected(AdapterView<?> parent, View view, int position, long id) {
            if (binding != null) onSelected.accept(position);
          }

          @Override
          public void onNothingSelected(AdapterView<?> parent) {}
        });
  }

  // 0 is the user's own drawing.
  private int getShapePosition() {
    List<PathPoint> stroke = binding.drawingView.getStroke();
    for (DrawingShape shape : DrawingShape.values()) {
      if (shape.matches(stroke)) return shape.ordinal() + 1;
    }
    return 0;
  }

  @SuppressLint("ClickableViewAccessibility")
  private void setupAutoSwitch() {
    binding.autoSwitch.setOnCheckedChangeListener(
        (v, isChecked) -> {
          if (isChecked == isRunning) return;
          if (isChecked) startDriving();
          else stopByUser();
          // Goes back off when the run could not start.
          v.setChecked(isRunning);
        });
    // Stop on finger down instead of waiting for the finger to lift.
    binding.autoSwitch.setOnTouchListener(
        (v, event) -> {
          if (!isRunning || event.getActionMasked() != MotionEvent.ACTION_DOWN) return false;
          stopByUser();
          return true;
        });
  }

  /** The same buttons as on the other driving screens. */
  private void setupControllerButtons() {
    binding.controllerContainer.speedInfo.setText(getString(R.string.speedInfo, "---,---"));
    setSpeedMode(getSpeedMode());
    // Also sets the drive mode.
    setControlMode(Enums.ControlMode.getByID(preferencesManager.getControlMode()));
    binding.controllerContainer.speedMode.setOnClickListener(
        v -> changeSpeed(Enums.Direction.CYCLIC));
    binding.controllerContainer.controlMode.setOnClickListener(
        v -> {
          Enums.ControlMode mode = Enums.ControlMode.getByID(preferencesManager.getControlMode());
          if (mode != null) setControlMode(Enums.switchControlMode(mode));
        });
    binding.controllerContainer.driveMode.setOnClickListener(v -> switchDriveMode());
  }

  private void switchDriveMode() {
    // Locked during a run, like the buttons on the screen.
    if (isRunning) return;
    Enums.DriveMode mode = Enums.switchDriveMode(vehicle.getDriveMode());
    preferencesManager.setDriveMode(mode.getValue());
    setDriveMode(mode);
  }

  private void changeSpeed(Enums.Direction direction) {
    if (isRunning) return;
    setSpeedMode(Enums.toggleSpeed(direction.getValue(), getSpeedMode()));
  }

  private Enums.SpeedMode getSpeedMode() {
    Enums.SpeedMode mode = Enums.SpeedMode.getByID(preferencesManager.getSpeedMode());
    return mode != null ? mode : Enums.SpeedMode.NORMAL;
  }

  private void setSpeedMode(Enums.SpeedMode speedMode) {
    // Null at the slowest and fastest speed.
    if (speedMode == null) return;
    switch (speedMode) {
      case SLOW:
        binding.controllerContainer.speedMode.setImageResource(R.drawable.ic_speed_low);
        break;
      case NORMAL:
        binding.controllerContainer.speedMode.setImageResource(R.drawable.ic_speed_medium);
        break;
      case FAST:
        binding.controllerContainer.speedMode.setImageResource(R.drawable.ic_speed_high);
        break;
    }
    preferencesManager.setSpeedMode(speedMode.getValue());
    vehicle.setSpeedMultiplier(speedMode.getValue());
  }

  private void setControlMode(Enums.ControlMode controlMode) {
    if (controlMode == null) return;
    preferencesManager.setControlMode(controlMode.getValue());
    switch (controlMode) {
      case GAMEPAD:
        binding.controllerContainer.controlMode.setImageResource(R.drawable.ic_controller);
        phoneController.disconnect();
        setDriveMode(Enums.DriveMode.getByID(preferencesManager.getDriveMode()));
        break;
      case PHONE:
        binding.controllerContainer.controlMode.setImageResource(R.drawable.ic_phone);
        if (hasControllerPermissions()) phoneController.connect(requireContext());
        // The phone and web controllers support one drive mode each.
        setDriveMode(Enums.DriveMode.DUAL);
        break;
      case WEBSERVER:
        binding.controllerContainer.controlMode.setImageResource(R.drawable.ic_server);
        if (hasControllerPermissions()) phoneController.connectWebServer();
        setDriveMode(Enums.DriveMode.GAME);
        break;
    }
    showButtons();
  }

  // Asks for them when missing.
  private boolean hasControllerPermissions() {
    if (PermissionUtils.hasControllerPermissions(requireActivity())) return true;
    requestPermissionLauncher.launch(Constants.PERMISSIONS_CONTROLLER);
    return false;
  }

  private void setDriveMode(Enums.DriveMode driveMode) {
    if (driveMode == null) return;
    switch (driveMode) {
      case DUAL:
        binding.controllerContainer.driveMode.setImageResource(R.drawable.ic_dual);
        break;
      case GAME:
        binding.controllerContainer.driveMode.setImageResource(R.drawable.ic_game);
        break;
      case JOYSTICK:
        binding.controllerContainer.driveMode.setImageResource(R.drawable.ic_joystick);
        break;
    }
    vehicle.setDriveMode(driveMode);
  }

  private void showMotorValues() {
    if (binding == null) return;
    binding.controllerContainer.controlInfo.setText(
        String.format(Locale.US, "%.0f,%.0f", vehicle.getLeftSpeed(), vehicle.getRightSpeed()));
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

  private void planPath() {
    int areaSize = preferencesManager.getDrawingSize();
    binding.drawingView.setAreaSize(areaSize);
    // The line is in fractions of the grid, so one unit is the whole area.
    List<PathPoint> stroke = binding.drawingView.getStroke();
    plannedPath = PathPlanner.plan(stroke, areaSize);
    startHeading = PathPlanner.startHeading(stroke, areaSize);
    if (!binding.drawingView.hasStroke()) {
      showStatus(R.string.drawing_hint);
    } else if (plannedPath.isEmpty()) {
      showStatus(R.string.drawing_too_short);
    } else {
      showStatus(R.string.drawing_ready);
    }
    float length = PathPlanner.drivingLength(plannedPath);
    binding.pathLength.setText(getString(R.string.drawing_length, length));
    binding.shapes.setSelection(getShapePosition());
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
    if (isRunning) return;
    showConnection();
    if (!isConnected()) {
      toast(R.string.line_follower_connect_first);
      return;
    }
    if (plannedPath.isEmpty()) {
      boolean hasStroke = binding.drawingView.hasStroke();
      toast(hasStroke ? R.string.drawing_too_short : R.string.drawing_hint);
      return;
    }
    if (!isTracking) {
      toast(R.string.drawing_not_tracking);
      return;
    }

    int speed = getSpeedMode().getValue();
    pathFollower = new PathFollower(plannedPath, speed / FULL_MOTOR_COMMAND);
    pathFollower.setCarSteering("RC_CAR".equals(vehicle.getVehicleType()));
    jumpFilter = new JumpFilter();
    arCore.setStartAnchorAtCurrentPose();
    runStartedNs = SystemClock.elapsedRealtimeNanos();
    binding.drawingView.clearTrail();
    binding.drawingView.setDrawingEnabled(false);
    trackingLostMs = 0;
    // The slow mode would leave too little power to turn.
    vehicle.setSpeedMultiplier(Math.max(speed, Enums.SpeedMode.NORMAL.getValue()));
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
    showStatus(R.string.drawing_ready);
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
      showMotorValues();
    }
    watchdogHandler.removeCallbacks(watchdog);
    arCore.detachAnchors();
    if (binding != null) {
      binding.drawingView.setDrawingEnabled(true);
      showButtons();
    }
  }

  private void restoreSpeedMode() {
    if (vehicle != null) vehicle.setSpeedMultiplier(getSpeedMode().getValue());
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
        showMotorValues();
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
    float scale = FULL_MOTOR_COMMAND / vehicle.getSpeedMultiplier();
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
    binding.status.setText(message);
  }

  private void toast(@StringRes int message) {
    Toast.makeText(requireContext(), message, Toast.LENGTH_SHORT).show();
  }

  private void showButtons() {
    binding.undo.setEnabled(!isRunning && binding.drawingView.canUndo());
    binding.redo.setEnabled(!isRunning && binding.drawingView.canRedo());
    binding.clear.setEnabled(!isRunning && binding.drawingView.hasStroke());
    enable(binding.sizes, !isRunning);
    enable(binding.shapes, !isRunning);
    boolean isGamepad = preferencesManager.getControlMode() == Enums.ControlMode.GAMEPAD.getValue();
    enable(binding.controllerContainer.controlMode, !isRunning);
    enable(binding.controllerContainer.driveMode, !isRunning && isGamepad);
    enable(binding.controllerContainer.speedMode, !isRunning);
    binding.autoSwitch.setChecked(isRunning);
  }

  // These do not grey out, so fade them.
  private static void enable(View button, boolean isEnabled) {
    button.setEnabled(isEnabled);
    button.setAlpha(isEnabled ? 1f : 0.5f);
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
    WebRtcServer.setLocalPreviewActive(this, false, null);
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
  protected void processControllerKeyData(String command) {
    if (binding == null) return;
    switch (command) {
      case Constants.CMD_DRIVE:
        showMotorValues();
        break;
      case Constants.CMD_DRIVE_MODE:
        switchDriveMode();
        break;
      case Constants.CMD_SPEED_DOWN:
        changeSpeed(Enums.Direction.DOWN);
        break;
      case Constants.CMD_SPEED_UP:
        changeSpeed(Enums.Direction.UP);
        break;
    }
  }

  @Override
  protected void processUSBData(String data) {
    if (binding == null) return;
    binding.controllerContainer.speedInfo.setText(
        getString(
            R.string.speedInfo,
            String.format(
                Locale.US, "%3.0f,%3.0f", vehicle.getLeftWheelRpm(), vehicle.getRightWheelRpm())));
  }
}
