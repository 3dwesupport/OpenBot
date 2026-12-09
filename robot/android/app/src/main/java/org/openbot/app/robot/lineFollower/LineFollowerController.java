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
  /** Line seen with this confidence in one frame ends the turn, so it never spins past it. */
  public static final double PIVOT_EXIT = 0.5;
  /** Line last seen at least this far off centre (%) decides the turn side when it is lost. */
  public static final double SIDE_POSITION = 20;
  /** Wheels closer than this were going straight (e.g. a gap), so creep ahead instead. */
  public static final double PIVOT_SIDE_MIN = 0.05;
  /** Robot stands still this long before turning, to kill its momentum. */
  public static final long PIVOT_STOP_MS = 150;
  /** Line not back after turning this long = line ended. */
  public static final long PIVOT_TIMEOUT_MS = 3000;
  /** Corner turn starts once the corner is this low in the picture (1 = bottom edge). */
  public static final double CORNER_TRIGGER_ROW = 0.65;
  /** Corner this low in the picture: start slowing down. */
  public static final double CORNER_BRAKE_ROW = 0.35;
  /** Share of speed removed at the trigger row. */
  public static final double CORNER_BRAKE = 0.5;
  /** Corner must be seen this many frames in a row, so one noisy frame never turns. */
  public static final int CORNER_CONFIRM_FRAMES = 3;
  /** A seen corner's turn side is kept this long, so a lost line turns the right way. */
  public static final long CORNER_MEMORY_MS = 800;
  /** Corner last seen this low and now gone = it passed under the camera, so turn now. */
  public static final double CORNER_PASSED_ROW = 0.45;
  /** Corner gone this many frames in a row counts as passed, so one missed frame never turns. */
  public static final int CORNER_PASSED_FRAMES = 2;
  /** After the trigger the robot creeps on this long so it turns on the corner itself. */
  public static final long CORNER_CREEP_MS = 400;
  /** Corners turning at least this far fold back, so the robot pivots before reaching them. */
  public static final double SHARP_CORNER_DEG = 100;
  /** Shorter creep for sharp corners, so the robot does not drive past the corner point. */
  public static final long SHARP_CORNER_CREEP_MS = 150;
  /** Line within this angle counts as lined up again after a corner turn. */
  public static final double ALIGN_DEG = 45;
  /** With the gyroscope: a corner turn must turn at least this far before taking a line. */
  public static final double MIN_CORNER_TURN_DEG = 30;
  /** With the gyroscope: a line pointing this close to straight back is the old track. */
  public static final double OLD_LINE_DEG = 30;
  /** With the gyroscope: on a sharp corner the spin stays calm from this far before its angle. */
  public static final double CALM_BEFORE_DEG = 60;
  /** With the gyroscope: spin stays calm until this far past the corner's turn angle. */
  public static final double CALM_AFTER_DEG = 30;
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
  private double lastPosition;
  private double meanConfidence = 1;
  private int cornerFrames;
  private long cornerStartMs;
  private double cornerDirection;
  // Turn angle (degrees, 0 or more) of the corner being turned and its creep time.
  private double cornerTurn;
  private long cornerCreepMs;
  private boolean leftOldLine;
  // Last confirmed corner ahead: turn side, angle, time and row.
  private double lastCornerDirection;
  private double lastCornerTurn;
  private long lastCornerMs;
  private double lastCornerRow;
  private boolean cornerKnown;
  private int cornerMissed;
  // When the current spin started; spin power grows the longer it lasts.
  private long spinStartMs;
  // Gyro heading (degrees) now and when the spin started; NaN without a gyroscope.
  private double heading = Double.NaN;
  private double spinStartHeading = Double.NaN;
  // Side of the line's end point when last seen; NaN until known.
  private double lastEndPct = Double.NaN;
  // Last command was a spin on the spot.
  private boolean spinning;
  private boolean wasSpinning;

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

  /** True when the last command spins the robot on the spot. */
  public synchronized boolean isSpinning() {
    return spinning;
  }

  /** Phone gyro heading in degrees, or NaN when there is no gyroscope. */
  public synchronized void setHeading(double degrees) {
    heading = degrees;
  }

  /** How long the current spin has gone without seeing a line; 0 when not spinning. */
  public synchronized long spinMs(long nowMs) {
    return spinning ? nowMs - spinStartMs : 0;
  }

  /** First frame arrived: the robot can be started. */
  public synchronized void onCameraReady() {
    if (state == LineFollowerState.IDLE) state = LineFollowerState.READY;
  }

  /** Returns false when not allowed (camera not ready). */
  public synchronized boolean start() {
    if (state == LineFollowerState.IDLE) return false;
    if (state.isRunning()) return true;
    steering.reset();
    steering.clearLastError();
    lastDrive = null;
    lastPosition = 0;
    meanConfidence = 1;
    cornerFrames = 0;
    cornerKnown = false;
    cornerMissed = 0;
    lastEndPct = Double.NaN;
    state = LineFollowerState.TRACKING;
    reason = StopReason.NONE;
    return true;
  }

  public synchronized void stop(StopReason why) {
    steering.reset();
    spinning = false;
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
    wasSpinning = spinning;
    spinning = false;
    if (state.isRunning()) {
      double seen = r.detected ? r.confidence : 0;
      meanConfidence = CONFIDENCE_SMOOTHING * meanConfidence + (1 - CONFIDENCE_SMOOTHING) * seen;
    }
    switch (state) {
      case TRACKING:
      case RECOVERING:
        // Kept every frame, so a turn decided on this frame knows where the line went.
        if (r.detected) remember(r);
        boolean cornerSeen = r.detected && r.hasCorner();
        // A missed frame only lowers the count, so a flickering corner is still caught.
        cornerFrames = cornerSeen ? cornerFrames + 1 : Math.max(0, cornerFrames - 1);
        cornerMissed = cornerSeen ? 0 : cornerMissed + 1;
        if (cornerSeen && cornerFrames >= CORNER_CONFIRM_FRAMES) {
          cornerKnown = true;
          lastCornerDirection = Math.signum(r.cornerTurnDeg);
          lastCornerTurn = Math.abs(r.cornerTurnDeg);
          lastCornerMs = nowMs;
          lastCornerRow = r.cornerRowPct;
          if (r.cornerRowPct >= CORNER_TRIGGER_ROW) {
            return startCorner(nowMs, speedScale * (1 - CORNER_BRAKE));
          }
        }
        // Fast robot: the corner went under the camera between frames.
        boolean cornerGone = cornerMissed >= CORNER_PASSED_FRAMES;
        if (cornerGone && cornerRecent(nowMs) && lastCornerRow >= CORNER_PASSED_ROW) {
          return startCorner(nowMs, speedScale * (1 - CORNER_BRAKE));
        }
        if (shouldPivot(r, nowMs)) return pivot(nowMs);
        if (!r.detected) return lose(nowMs, speedScale);
        return follow(r, cornerSeen ? speedScale * cornerBrake(r.cornerRowPct) : speedScale, nowMs);
      case LINE_LOST:
        if (shouldPivot(r, nowMs)) return pivot(nowMs);
        if (r.detected) return recover(r, speedScale, nowMs);
        if (nowMs - lostSinceMs >= LINE_LOST_TIMEOUT_MS) {
          stop(StopReason.LINE_ENDED);
          return STOP;
        }
        return creep(speedScale);
      case PIVOTING:
        if (r.detected && r.confidence >= PIVOT_EXIT && !isOldLine(r, pivotDirection)) {
          return recover(r, speedScale, nowMs);
        }
        if (nowMs - pivotStartMs >= PIVOT_TIMEOUT_MS) {
          stop(StopReason.LINE_ENDED);
          return STOP;
        }
        if (nowMs - pivotStartMs < PIVOT_STOP_MS) return STOP;
        return spin(pivotDirection, speedScale, nowMs, r.detected);
      case CORNER_TURN:
        return cornerTurn(r, nowMs, speedScale);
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
    boolean cornerTooLong =
        state == LineFollowerState.CORNER_TURN && nowMs - cornerStartMs >= cornerTimeoutMs();
    if (lostTooLong || pivotTooLong || cornerTooLong) {
      stop(StopReason.LINE_ENDED);
      return true;
    }
    return false;
  }

  // 1 far from the corner, less as it gets closer.
  static double cornerBrake(double rowPct) {
    double near = (rowPct - CORNER_BRAKE_ROW) / (CORNER_TRIGGER_ROW - CORNER_BRAKE_ROW);
    return 1 - CORNER_BRAKE * Math.max(0, Math.min(1, near));
  }

  private Control follow(LineTrackingResult r, double speedScale, long nowMs) {
    double ramp = 1;
    if (state == LineFollowerState.RECOVERING) {
      double progress = (nowMs - recoverStartMs) / (double) RECOVER_RAMP_MS;
      if (progress >= 1) state = LineFollowerState.TRACKING;
      ramp = 0.4 + 0.6 * Math.min(1, Math.max(0, progress));
    }
    lastDrive = steering.compute(r, speedScale * ramp, r.timestampMs);
    remember(r);
    return lastDrive;
  }

  private Control recover(LineTrackingResult r, double speedScale, long nowMs) {
    steering.reset();
    state = LineFollowerState.RECOVERING;
    recoverStartMs = nowMs;
    lastDrive = steering.compute(r, speedScale * 0.4, r.timestampMs);
    remember(r);
    return lastDrive;
  }

  private void remember(LineTrackingResult r) {
    lastPosition = r.positionPct;
    if (!Double.isNaN(r.endPositionPct)) lastEndPct = r.endPositionPct;
  }

  private boolean cornerRecent(long nowMs) {
    return cornerKnown && nowMs - lastCornerMs <= CORNER_MEMORY_MS;
  }

  // 1 = right, -1 = left, 0 = unknown: recent corner, then line end, then line, then wheels.
  private double turnSide(long nowMs) {
    if (lastDrive == null) return 0;
    if (cornerRecent(nowMs) && lastCornerDirection != 0) return lastCornerDirection;
    if (Math.abs(lastEndPct) >= SIDE_POSITION) return Math.signum(lastEndPct);
    if (Math.abs(lastPosition) >= SIDE_POSITION) return Math.signum(lastPosition);
    double diff = lastDrive.getLeft() - lastDrive.getRight();
    return Math.abs(diff) < PIVOT_SIDE_MIN ? 0 : Math.signum(diff);
  }

  // Line gone or barely seen while the robot was turning (e.g. a sharp corner overshot).
  private boolean shouldPivot(LineTrackingResult r, long nowMs) {
    return (!r.detected || meanConfidence < PIVOT_ENTER) && turnSide(nowMs) != 0;
  }

  // Stops first; the turn starts after PIVOT_STOP_MS.
  private Control pivot(long nowMs) {
    state = LineFollowerState.PIVOTING;
    pivotStartMs = nowMs;
    pivotDirection = turnSide(nowMs);
    steering.reset();
    return STOP;
  }

  // Corner reached: creep onto it, stop, then spin toward the new line.
  private Control startCorner(long nowMs, double speedScale) {
    state = LineFollowerState.CORNER_TURN;
    cornerStartMs = nowMs;
    cornerDirection = lastCornerDirection;
    cornerTurn = lastCornerTurn;
    cornerCreepMs = cornerTurn >= SHARP_CORNER_DEG ? SHARP_CORNER_CREEP_MS : CORNER_CREEP_MS;
    cornerKnown = false;
    leftOldLine = false;
    cornerFrames = 0;
    steering.reset();
    return steering.search(speedScale);
  }

  private Control cornerTurn(LineTrackingResult r, long nowMs, double speedScale) {
    long t = nowMs - cornerStartMs;
    if (t < cornerCreepMs) return steering.search(speedScale);
    if (t < cornerCreepMs + PIVOT_STOP_MS) return STOP;
    if (t >= cornerTimeoutMs()) {
      stop(StopReason.LINE_ENDED);
      return STOP;
    }
    boolean aligned = r.detected && Math.abs(r.angleDeg) <= ALIGN_DEG;
    // The old line is lined up at first; wait until the spin has turned away from it.
    double turned = turnedDeg();
    if (Double.isNaN(turned) ? !aligned : turned >= MIN_CORNER_TURN_DEG) leftOldLine = true;
    if (leftOldLine && aligned && r.confidence >= PIVOT_EXIT && !isOldLine(r, cornerDirection)) {
      return recover(r, speedScale, nowMs);
    }
    // Sharp corner: near its angle the new line comes into view, so no power ramp (no blur).
    boolean calm =
        cornerTurn >= SHARP_CORNER_DEG
            && !Double.isNaN(turned)
            && turned >= cornerTurn - CALM_BEFORE_DEG
            && turned <= cornerTurn + CALM_AFTER_DEG;
    return spin(cornerDirection, speedScale, nowMs, r.detected || calm);
  }

  // calm restarts the power ramp, e.g. when a line is in view, so the robot slows down near it.
  private Control spin(double direction, double speedScale, long nowMs, boolean calm) {
    if (!wasSpinning) spinStartHeading = heading;
    if (!wasSpinning || calm) spinStartMs = nowMs;
    spinning = true;
    return steering.pivot(direction, speedScale);
  }

  // How far the current spin has turned (gyro); NaN when unknown.
  private double turnedDeg() {
    if (!wasSpinning || Double.isNaN(heading) || Double.isNaN(spinStartHeading)) return Double.NaN;
    return Math.abs(heading - spinStartHeading);
  }

  // Line points back the way the robot came (spin turn + line angle), so it is the old track.
  private boolean isOldLine(LineTrackingResult r, double direction) {
    double turned = turnedDeg();
    if (Double.isNaN(turned)) return false;
    double lineDeg = Math.signum(direction) * turned + r.angleDeg;
    double fromStart = Math.abs((lineDeg % 360 + 540) % 360 - 180);
    return fromStart >= 180 - OLD_LINE_DEG;
  }

  private long cornerTimeoutMs() {
    return cornerCreepMs + PIVOT_STOP_MS + PIVOT_TIMEOUT_MS;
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
