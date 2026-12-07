package org.openbot.app.robot.lineFollower;

import org.openbot.app.robot.lineFollower.LineFollowerState.StopReason;
import org.openbot.app.robot.vehicle.Control;

/** State machine: motor command per frame, stops on any failure. Thread safe. */
public class LineFollowerController {
  /** After this long searching without the line the robot stops for good (line ended). */
  public static final long LINE_LOST_TIMEOUT_MS = 500;
  /** Speed ramps back up over this time after the line is found again. */
  public static final long RECOVER_RAMP_MS = 400;
  /** No processed frame for this long while running = camera stalled. */
  public static final long CAMERA_TIMEOUT_MS = 300;
  /** Line lost or mean confidence below this starts a turn toward the line. */
  public static final double PIVOT_ENTER = 0.3;
  /** Mean confidence at or above this ends the turn and resumes following. */
  public static final double PIVOT_EXIT = 0.65;
  /** Wheels closer than this were going straight (e.g. a gap), so creep ahead instead. */
  public static final double PIVOT_SIDE_MIN = 0.05;
  /** Robot stands still this long before turning, to kill its momentum. */
  public static final long PIVOT_STOP_MS = 150;
  /** Line not back after turning this long = line ended. */
  public static final long PIVOT_TIMEOUT_MS = 3000;
  /** Weight of the old mean per frame; 0.5 averages about the last 3 frames. */
  public static final double CONFIDENCE_SMOOTHING = 0.5;

  public static final Control STOP = new Control(0, 0);

  private final LineSteering steering;
  private LineFollowerState state = LineFollowerState.IDLE;
  private StopReason reason = StopReason.NONE;
  private long lostSinceMs;
  private long recoverStartMs;
  private long pivotStartMs;
  private double pivotDirection;
  // Last wheel command while following; null until the line was seen since start.
  private Control lastDrive;
  private double meanConfidence = 1;

  public LineFollowerController(LineSteering steering) {
    this.steering = steering;
  }

  public synchronized LineFollowerState getState() {
    return state;
  }

  public synchronized StopReason getStopReason() {
    return reason;
  }

  /** Line confidence averaged over the last frames, 0-1. */
  public synchronized double getMeanConfidence() {
    return meanConfidence;
  }

  public synchronized void applySettings(LineFollowerSettings settings) {
    steering.apply(settings);
  }

  /** First frame arrived: the robot can be started. */
  public synchronized void onCameraReady() {
    if (state == LineFollowerState.IDLE) state = LineFollowerState.READY;
  }

  public synchronized void setCalibrating(boolean calibrating) {
    if (state.isRunning()) return;
    if (calibrating) state = LineFollowerState.CALIBRATING;
    else if (state == LineFollowerState.CALIBRATING) state = LineFollowerState.READY;
  }

  /** Returns false when not allowed (camera not ready or calibrating). */
  public synchronized boolean start() {
    if (state == LineFollowerState.IDLE || state == LineFollowerState.CALIBRATING) return false;
    if (state.isRunning()) return true;
    steering.reset();
    steering.clearLastError();
    lastDrive = null;
    meanConfidence = 1;
    state = LineFollowerState.TRACKING;
    reason = StopReason.NONE;
    return true;
  }

  public synchronized void stop(StopReason why) {
    steering.reset();
    if (why == StopReason.USER || why == StopReason.PAUSED || why == StopReason.MANUAL_OVERRIDE) {
      state = state == LineFollowerState.IDLE ? LineFollowerState.IDLE : LineFollowerState.STOPPED;
    } else if (why == StopReason.LINE_ENDED) {
      state = LineFollowerState.STOPPED;
    } else {
      state = LineFollowerState.ERROR;
    }
    reason = why;
  }

  /** Motor command for one processed frame. speedScale 0-1 comes from the speed limiter. */
  public synchronized Control onFrame(LineTrackingResult r, double speedScale, long nowMs) {
    if (state.isRunning()) {
      double seen = r.detected ? r.confidence : 0;
      meanConfidence = CONFIDENCE_SMOOTHING * meanConfidence + (1 - CONFIDENCE_SMOOTHING) * seen;
    }
    switch (state) {
      case TRACKING:
      case RECOVERING:
        if (shouldPivot(r)) return pivot(nowMs);
        if (!r.detected) return lose(nowMs, speedScale);
        return follow(r, speedScale, nowMs);
      case LINE_LOST:
        if (shouldPivot(r)) return pivot(nowMs);
        if (r.detected) return recover(r, speedScale, nowMs);
        if (nowMs - lostSinceMs >= LINE_LOST_TIMEOUT_MS) {
          stop(StopReason.LINE_ENDED);
          return STOP;
        }
        return creep(speedScale);
      case PIVOTING:
        if (r.detected && meanConfidence >= PIVOT_EXIT) return recover(r, speedScale, nowMs);
        if (nowMs - pivotStartMs >= PIVOT_TIMEOUT_MS) {
          stop(StopReason.LINE_ENDED);
          return STOP;
        }
        if (nowMs - pivotStartMs < PIVOT_STOP_MS) return STOP;
        return steering.pivot(pivotDirection, speedScale);
      default:
        return STOP;
    }
  }

  /** Watchdog; returns true when it just stopped the robot. */
  public synchronized boolean check(long nowMs, long lastFrameMs, boolean connected) {
    if (!state.isRunning()) return false;
    if (!connected) {
      stop(StopReason.CONNECTION_LOST);
      return true;
    }
    if (nowMs - lastFrameMs > CAMERA_TIMEOUT_MS) {
      stop(StopReason.CAMERA_STALLED);
      return true;
    }
    boolean lostTooLong =
        state == LineFollowerState.LINE_LOST && nowMs - lostSinceMs >= LINE_LOST_TIMEOUT_MS;
    boolean pivotTooLong =
        state == LineFollowerState.PIVOTING && nowMs - pivotStartMs >= PIVOT_TIMEOUT_MS;
    if (lostTooLong || pivotTooLong) {
      stop(StopReason.LINE_ENDED);
      return true;
    }
    return false;
  }

  private Control follow(LineTrackingResult r, double speedScale, long nowMs) {
    double ramp = 1;
    if (state == LineFollowerState.RECOVERING) {
      double progress = (nowMs - recoverStartMs) / (double) RECOVER_RAMP_MS;
      if (progress >= 1) state = LineFollowerState.TRACKING;
      ramp = 0.4 + 0.6 * Math.min(1, Math.max(0, progress));
    }
    lastDrive = steering.compute(r, speedScale * ramp, r.timestampMs);
    return lastDrive;
  }

  private Control recover(LineTrackingResult r, double speedScale, long nowMs) {
    steering.reset();
    state = LineFollowerState.RECOVERING;
    recoverStartMs = nowMs;
    lastDrive = steering.compute(r, speedScale * 0.4, r.timestampMs);
    return lastDrive;
  }

  // 1 = left wheel was faster (turning right), -1 = right wheel faster, 0 = straight or unknown.
  private double turnSide() {
    if (lastDrive == null) return 0;
    double diff = lastDrive.getLeft() - lastDrive.getRight();
    return Math.abs(diff) < PIVOT_SIDE_MIN ? 0 : Math.signum(diff);
  }

  // Line gone or barely seen while the robot was turning (e.g. a sharp corner overshot).
  private boolean shouldPivot(LineTrackingResult r) {
    return (!r.detected || meanConfidence < PIVOT_ENTER) && turnSide() != 0;
  }

  // Stops first; the turn starts after PIVOT_STOP_MS.
  private Control pivot(long nowMs) {
    state = LineFollowerState.PIVOTING;
    pivotStartMs = nowMs;
    pivotDirection = turnSide();
    steering.reset();
    return STOP;
  }

  private Control lose(long nowMs, double speedScale) {
    state = LineFollowerState.LINE_LOST;
    lostSinceMs = nowMs;
    steering.reset();
    return creep(speedScale);
  }

  // Never seen the line since start: no idea where it is, so stay still.
  private Control creep(double speedScale) {
    if (lastDrive == null) return STOP;
    return steering.search(speedScale);
  }
}
