package org.openbot.app.robot.lineFollower;

import org.openbot.app.robot.vehicle.Control;

/** Turns line position and angle into left/right wheel speeds (-1 to 1). */
public class LineSteering {
  /** At 60 degrees or more the base speed drops by this share. */
  public static final double CURVE_SLOWDOWN = 0.6;

  public static final double CURVE_FULL_DEG = 60;
  /** Bends below this count as straight and do not slow the robot. */
  public static final double CURVE_START_DEG = 10;
  /** At the full turn the base speed drops by a further share. */
  public static final double TURN_SLOWDOWN = 0.5;
  /** At the full turn the inner wheel may reverse down to this speed. */
  public static final double PIVOT_REVERSE = 0.3;
  /** Inner wheel runs backwards at this share of the outer wheel while turning to find the line. */
  public static final double SPIN_REVERSE_SHARE = 1.0;
  /** Line this far off centre (%) starts the edge guard. */
  public static final double EDGE_START = 40;
  /** Line this far off centre (%): no forward drive, only turning back to the line. */
  public static final double EDGE_FULL = 80;
  /** Extra pull toward the line at the edge, so the robot never steers it out of view. */
  public static final double EDGE_GAIN = 1.0;
  /** Extra steering from the bend ahead at full speed; less at lower speed. */
  public static final double LOOKAHEAD_GAIN = 0.8;
  /** Turn changes smaller than this are treated as noise and smoothed. */
  public static final double SMOOTH_BAND = 0.15;
  /** Share of a small turn change applied per frame; 1 = no smoothing. */
  public static final double SMOOTHING = 0.5;
  /** Forward speed while the line is lost on a straight, e.g. over a gap. */
  public static final double SEARCH_SPEED = 0.25;

  private final PidController pid = new PidController(1, 0, 0);
  private LineFollowerSettings s = new LineFollowerSettings();
  private double lastError = Double.NaN;
  private double lastTurn = Double.NaN;

  public void apply(LineFollowerSettings settings) {
    s = settings;
  }

  public void reset() {
    pid.reset();
    lastTurn = Double.NaN;
  }

  /** Forgets where the line was last seen, e.g. on start. */
  public void clearLastError() {
    lastError = Double.NaN;
  }

  /** Error of the last computed frame; NaN when no line was seen since clearLastError(). */
  public double lastError() {
    return lastError;
  }

  /** Weighted error: angle term plus position term, about -1.3 to 1.3. */
  public static double combinedError(LineTrackingResult r, double kAngle, double kPos) {
    return kAngle * r.angleDeg / 90.0 + kPos * r.positionPct / 100.0;
  }

  /** speedScale (0-1) lowers the base speed, e.g. on slow phones or while recovering. */
  public Control compute(LineTrackingResult r, double speedScale, long timeMs) {
    double gain = Math.max(0.01, s.steeringGain);
    pid.setGains(1, 0, s.kD);
    pid.setOutputLimit(s.maxCorrection / gain);
    // Edge guard: the closer the line is to the picture edge, the less forward and more turn.
    double edge = edgeShare(r);
    double error =
        combinedError(r, s.kAngle, s.kPos)
            + lookAhead(r, speedScale)
            + EDGE_GAIN * edge * r.positionPct / 100.0;
    lastError = error;
    double turn = clamp(gain * pid.update(error, timeMs), -s.maxCorrection, s.maxCorrection);
    turn = smooth(turn);

    // Upper zones see a sharp bend before the robot reaches it, so brake on either.
    double bend = Math.abs(r.angleDeg);
    if (!Double.isNaN(r.curveDeg)) bend = Math.max(bend, Math.abs(r.curveDeg));
    double curve = clamp((bend - CURVE_START_DEG) / (CURVE_FULL_DEG - CURVE_START_DEG), 0, 1);
    double base = s.baseSpeed * clamp(speedScale, 0, 1) * (1 - CURVE_SLOWDOWN * curve) * (1 - edge);

    // Turn above half the max correction: slow down more and let the inner wheel reverse.
    double sharp = clamp((Math.abs(turn) / s.maxCorrection - 0.5) / 0.5, 0, 1);
    base *= 1 - TURN_SLOWDOWN * sharp;
    double minSpeed = Math.min(s.minSpeed, -PIVOT_REVERSE * sharp);
    return mix(base, turn, minSpeed, s.maxSpeed);
  }

  /** 0 with the line near the centre, 1 at EDGE_FULL or beyond. */
  static double edgeShare(LineTrackingResult r) {
    return clamp((Math.abs(r.positionPct) - EDGE_START) / (EDGE_FULL - EDGE_START), 0, 1);
  }

  /** Steers toward the bend the upper zones see; grows with speed so fast runs turn earlier. */
  double lookAhead(LineTrackingResult r, double speedScale) {
    // A sharp corner is turned on the spot when reached, not cut early.
    if (Double.isNaN(r.curveDeg) || r.hasCorner()) return 0;
    double bend = Math.max(0, Math.abs(r.curveDeg) - CURVE_START_DEG) * Math.signum(r.curveDeg);
    double speed = clamp(s.baseSpeed * clamp(speedScale, 0, 1), 0, 1);
    return LOOKAHEAD_GAIN * speed * bend / 90.0;
  }

  // Small jumps (camera noise) are smoothed; big ones (a corner) pass at once.
  private double smooth(double turn) {
    if (!Double.isNaN(lastTurn) && Math.abs(turn - lastTurn) < SMOOTH_BAND) {
      turn = lastTurn + SMOOTHING * (turn - lastTurn);
    }
    lastTurn = turn;
    return turn;
  }

  /** Command while the line is lost on a straight: creeps straight ahead. */
  public Control search(double speedScale) {
    double forward = Math.min(s.baseSpeed, SEARCH_SPEED) * clamp(speedScale, 0, 1);
    return new Control((float) forward, (float) forward);
  }

  /** Spins on its axis: outer wheel full forward, inner wheel backwards; above 0 turns right. */
  public Control pivot(double direction, double speedScale) {
    float outer = (float) (s.maxSpeed * clamp(speedScale, 0, 1));
    float inner = (float) (-SPIN_REVERSE_SHARE * outer);
    return direction > 0 ? new Control(outer, inner) : new Control(inner, outer);
  }

  /** Left = base + turn, right = base - turn; keeps the turn when hitting the speed limits. */
  static Control mix(double base, double turn, double minSpeed, double maxSpeed) {
    double left = base + turn;
    double right = base - turn;
    double high = Math.max(left, right);
    if (high > maxSpeed) {
      left -= high - maxSpeed;
      right -= high - maxSpeed;
    }
    return new Control(
        (float) clamp(left, minSpeed, maxSpeed), (float) clamp(right, minSpeed, maxSpeed));
  }

  private static double clamp(double value, double min, double max) {
    return Math.max(min, Math.min(max, value));
  }
}
