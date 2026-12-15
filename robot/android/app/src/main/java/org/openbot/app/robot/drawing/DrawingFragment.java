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
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.StringRes;
import com.google.ar.core.Pose;
import com.google.ar.core.TrackingFailureReason;
import com.google.ar.core.exceptions.CameraNotAvailableException;
import com.google.ar.core.exceptions.UnavailableException;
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
import org.openbot.app.robot.utils.PermissionUtils;
import org.openbot.app.robot.vehicle.Control;
import org.openbot.app.robot.vehicle.Vehicle;
import timber.log.Timber;

/**
 * The user draws a line on a grid and the robot drives it on the floor. The robot's position comes
 * from ARCore, like in point goal navigation.
 */
public class DrawingFragment extends ControlsFragment implements ArCoreListener {

  // The grid is a 1 m x 1 m patch of floor.
  private static final int GRID_CELLS = 5;
  private static final float CELL_SIZE_M = 0.2f;

  private static final float FULL_MOTOR_COMMAND = 255f;

  // ARCore calls back every frame (~33 ms); this long without one means the app is stuck.
  private static final long WATCHDOG_TIMEOUT_MS = 700;
  private static final long WATCHDOG_CHECK_MS = 200;
  // Driving on frames that waited this long in the main-thread queue would be late anyway.
  private static final long MAX_FRAME_AGE_MS = 100;
  // Resend the stop once in case the first command got lost over Bluetooth.
  private static final long STOP_RESEND_MS = 100;

  private FragmentDrawingBinding binding;
  private Handler handlerMain;
  private ArCore arCore;
  private HandlerThread watchdogThread;
  private Handler watchdogHandler;
  private boolean isPermissionRequested = false;

  private List<PathPoint> plannedPath = Collections.emptyList();
  private PathFollower pathFollower;
  private boolean isTracking = false;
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

    binding.drawingView.setGrid(GRID_CELLS, CELL_SIZE_M);
    binding.drawingView.setOnStrokeFinishedListener(this::onStrokeFinished);
    binding.clear.setOnClickListener(v -> clearDrawing());
    binding.start.setOnClickListener(v -> startDriving());
    setupStopButton();
    showStatus(R.string.drawing_hint);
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

  private void onStrokeFinished() {
    plannedPath =
        PathPlanner.plan(binding.drawingView.getStroke(), binding.drawingView.getMetersPerPixel());
    if (plannedPath.isEmpty()) {
      showStatus(R.string.drawing_too_short);
    } else {
      showStatus(R.string.drawing_ready);
    }
    showIdleButtons();
  }

  private void clearDrawing() {
    binding.drawingView.clear();
    plannedPath = Collections.emptyList();
    showStatus(R.string.drawing_hint);
    showIdleButtons();
  }

  private void startDriving() {
    if (isRunning || plannedPath.isEmpty() || vehicle == null) return;
    if (!isTracking) {
      showStatus(R.string.drawing_not_tracking);
      return;
    }

    pathFollower = new PathFollower(plannedPath);
    arCore.setStartAnchorAtCurrentPose();
    runStartedNs = SystemClock.elapsedRealtimeNanos();
    binding.drawingView.clearTrail();
    binding.drawingView.setDrawingEnabled(false);
    lastUpdateMs = SystemClock.elapsedRealtime();
    isRunning = true;
    showStatus(R.string.drawing_driving);
    showRunningButtons();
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
    }
    watchdogHandler.removeCallbacks(watchdog);
    arCore.detachAnchors();
    if (binding != null) {
      binding.drawingView.setDrawingEnabled(true);
      showIdleButtons();
    }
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
    driveAlongPath(startPose, currentPose);
  }

  private void driveAlongPath(Pose startPose, Pose currentPose) {
    // ARCore looks along -z with x to the right; the path frame is x right, y forward.
    Pose poseInStartFrame = startPose.inverse().compose(currentPose);
    float[] forward = poseInStartFrame.rotateVector(new float[] {0f, 0f, -1f});
    float x = poseInStartFrame.tx();
    float y = -poseInStartFrame.tz();
    float heading = (float) Math.atan2(forward[0], -forward[2]);

    Control control = pathFollower.update(x, y, heading);
    binding.drawingView.setRobotPosition(x, y);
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
    if (isRunning) finishRun(R.string.tracking_lost);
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

  private void showIdleButtons() {
    binding.stop.setVisibility(View.GONE);
    binding.clear.setVisibility(
        binding.drawingView.getStroke().isEmpty() ? View.GONE : View.VISIBLE);
    binding.start.setVisibility(plannedPath.isEmpty() ? View.GONE : View.VISIBLE);
  }

  private void showRunningButtons() {
    binding.clear.setVisibility(View.GONE);
    binding.start.setVisibility(View.GONE);
    binding.stop.setVisibility(View.VISIBLE);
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
    resume();
  }

  @Override
  public void onPause() {
    super.onPause();

    // Leaving the screen must never leave the robot driving.
    if (isRunning) stop();
    isTracking = false;
    arCore.pause();
  }

  @Override
  public void onDestroyView() {
    super.onDestroyView();
    binding = null;
  }

  @Override
  public void onDestroy() {
    super.onDestroy();

    if (vehicle != null && isRunning) vehicle.stopBot();
    isRunning = false;
    watchdogThread.quitSafely();
    arCore.closeSession();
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
