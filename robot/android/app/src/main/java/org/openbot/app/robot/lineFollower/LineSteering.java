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
  public static final double CURVE_SLOWDOWN = 0.5;

  public static final double CURVE_FULL_DEG = 60;

  private final PidController pid = new PidController(1, 0, 0);
  private LineFollowerSettings s = new LineFollowerSettings();

  public void apply(LineFollowerSettings settings) {
    s = settings;
  }

  public void reset() {
    pid.reset();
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
    double turn = clamp(gain * pid.update(error, timeMs), -s.maxCorrection, s.maxCorrection);

    double curve = Math.min(1, Math.abs(r.angleDeg) / CURVE_FULL_DEG);
    double base = s.baseSpeed * clamp(speedScale, 0, 1) * (1 - CURVE_SLOWDOWN * curve);
    return mix(base, turn, s.minSpeed, s.maxSpeed);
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
