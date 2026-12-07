package org.openbot.app.robot.lineFollower;

import org.openbot.app.robot.lineFollower.LineFollowerState.StopReason;
import org.openbot.app.robot.vehicle.Control;

/** State machine: motor command per frame, stops on any failure. Thread safe. */
public class LineFollowerController {
  /** After this long without the line the robot stops for good (line ended). */
  public static final long LINE_LOST_TIMEOUT_MS = 500;
  /** Speed ramps back up over this time after the line is found again. */
  public static final long RECOVER_RAMP_MS = 400;
  /** No processed frame for this long while running = camera stalled. */
  public static final long CAMERA_TIMEOUT_MS = 300;

  public static final Control STOP = new Control(0, 0);

  private final LineSteering steering;
  private LineFollowerState state = LineFollowerState.IDLE;
  private StopReason reason = StopReason.NONE;
  private long lostSinceMs;
  private long recoverStartMs;

  public LineFollowerController(LineSteering steering) {
    this.steering = steering;
  }

  public synchronized LineFollowerState getState() {
    return state;
  }

  public synchronized StopReason getStopReason() {
    return reason;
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
    switch (state) {
      case TRACKING:
        if (!r.detected) return lose(nowMs);
        return steering.compute(r, speedScale, r.timestampMs);
      case RECOVERING:
        if (!r.detected) return lose(nowMs);
        double progress = (nowMs - recoverStartMs) / (double) RECOVER_RAMP_MS;
        if (progress >= 1) state = LineFollowerState.TRACKING;
        double ramp = 0.4 + 0.6 * Math.min(1, Math.max(0, progress));
        return steering.compute(r, speedScale * ramp, r.timestampMs);
      case LINE_LOST:
        if (r.detected) {
          steering.reset();
          state = LineFollowerState.RECOVERING;
          recoverStartMs = nowMs;
          return steering.compute(r, speedScale * 0.4, r.timestampMs);
        }
        if (nowMs - lostSinceMs >= LINE_LOST_TIMEOUT_MS) stop(StopReason.LINE_ENDED);
        return STOP;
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
    if (state == LineFollowerState.LINE_LOST && nowMs - lostSinceMs >= LINE_LOST_TIMEOUT_MS) {
      stop(StopReason.LINE_ENDED);
      return true;
    }
    return false;
  }

  private Control lose(long nowMs) {
    state = LineFollowerState.LINE_LOST;
    lostSinceMs = nowMs;
    steering.reset();
    return STOP;
  }
}
