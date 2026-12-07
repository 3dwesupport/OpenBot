package org.openbot.app.robot.lineFollower;

import org.openbot.app.robot.vehicle.Control;

/** Turns line position and angle into left/right wheel speeds (-1 to 1). */
public class LineSteering {
  public enum Mode {
    SIMPLE,
    PID;

    public static Mode fromName(String name) {
      for (Mode mode : values()) {
        if (mode.name().equals(name)) return mode;
      }
      return SIMPLE;
    }
  }

  /** At 60 degrees or more the base speed drops by this share. */
  public static final double CURVE_SLOWDOWN = 0.7;

  public static final double CURVE_FULL_DEG = 60;
  /** Bends below this count as straight and do not slow the robot. */
  public static final double CURVE_START_DEG = 10;
  /** At the full turn the base speed drops by a further share. */
  public static final double TURN_SLOWDOWN = 0.5;
  /** At the full turn the inner wheel may reverse down to this speed. */
  public static final double PIVOT_REVERSE = 0.3;
  /** Inner wheel runs backwards at this share of the outer wheel while turning to find the line. */
  public static final double SPIN_REVERSE_SHARE = 1.0;
  /** Forward speed while the line is lost on a straight, e.g. over a gap. */
  public static final double SEARCH_SPEED = 0.25;

  private final PidController pid = new PidController(1, 0, 0);
  private LineFollowerSettings s = new LineFollowerSettings();
  private double lastError = Double.NaN;

  public void apply(LineFollowerSettings settings) {
    s = settings;
  }

  public void reset() {
    pid.reset();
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
    if (s.steeringMode == Mode.PID) pid.setGains(s.kp, s.ki, s.kd);
    else pid.setGains(1, 0, s.kD);
    pid.setOutputLimit(s.maxCorrection / gain);
    double error = combinedError(r, s.kAngle, s.kPos);
    lastError = error;
    double turn = clamp(gain * pid.update(error, timeMs), -s.maxCorrection, s.maxCorrection);

    // Upper zones see a sharp bend before the robot reaches it, so brake on either.
    double bend = Math.abs(r.angleDeg);
    if (!Double.isNaN(r.curveDeg)) bend = Math.max(bend, Math.abs(r.curveDeg));
    double curve = clamp((bend - CURVE_START_DEG) / (CURVE_FULL_DEG - CURVE_START_DEG), 0, 1);
    double base = s.baseSpeed * clamp(speedScale, 0, 1) * (1 - CURVE_SLOWDOWN * curve);

    // Turn above half the max correction: slow down more and let the inner wheel reverse.
    double sharp = clamp((Math.abs(turn) / s.maxCorrection - 0.5) / 0.5, 0, 1);
    base *= 1 - TURN_SLOWDOWN * sharp;
    double minSpeed = Math.min(s.minSpeed, -PIVOT_REVERSE * sharp);
    return mix(base, turn, minSpeed, s.maxSpeed);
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
