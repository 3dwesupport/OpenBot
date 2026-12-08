package org.openbot.app.robot.lineFollower;

import org.openbot.app.robot.vehicle.Control;

/** Lifts wheel commands so the motors still turn after the Slow / Normal / Fast multiplier. */
public final class MotorPower {
  /** Least motor power (share of full) that still turns the wheels. */
  public static final double MIN_POWER = 0.5;
  /** Commands smaller than this mean "wheel still", so tight turns stay possible. */
  public static final double DEADZONE = 0.1;
  /** Real motor power for spinning on the spot, the same in every speed mode. */
  public static final double SPIN_POWER = 0.65;
  /** Spin power added per second while the line is not found (tyres may grip hard). */
  public static final double SPIN_RAMP_PER_S = 0.15;
  /** Spin power never goes above this, so the camera can still see the line. */
  public static final double SPIN_MAX_POWER = 0.85;

  private MotorPower() {}

  /** Extra spin power after spinning this long, up to full power. */
  public static double spinRamp(long spinMs) {
    return Math.min(SPIN_MAX_POWER - SPIN_POWER, SPIN_RAMP_PER_S * Math.max(0, spinMs) / 1000.0);
  }

  /**
   * multiplier is the speed mode value, 0-255. boost: extra real power (0-1) while the robot is
   * stuck. spin: c turns the robot on the spot, so both wheels get SPIN_POWER whatever the speed
   * mode.
   */
  public static Control compensate(Control c, int multiplier, double boost, boolean spin) {
    double share = multiplier / 255.0;
    if (share <= 0) return c;
    if (spin) {
      double command = Math.min(1, Math.min(1, SPIN_POWER + boost) / share);
      return new Control(
          (float) (Math.signum(c.getLeft()) * command),
          (float) (Math.signum(c.getRight()) * command));
    }
    double floor = Math.min(1, (MIN_POWER + boost) / share);
    return new Control((float) lift(c.getLeft(), floor), (float) lift(c.getRight(), floor));
  }

  // Maps DEADZONE..1 onto floor..1, keeping the sign; smaller values stop the wheel.
  static double lift(double value, double floor) {
    double a = Math.min(1, Math.abs(value));
    if (a < DEADZONE) return 0;
    double t = (a - DEADZONE) / (1 - DEADZONE);
    return Math.signum(value) * (floor + (1 - floor) * t);
  }
}
