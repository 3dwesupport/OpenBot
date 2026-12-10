package org.openbot.app.robot.lineFollower;

import org.openbot.app.robot.vehicle.Control;

/** Lifts wheel commands so motors still turn after the speed multiplier. */
public final class MotorPower {
  /** Least motor power (share of full) that still turns the wheels. */
  public static final double MIN_POWER = 0.5;
  /** Commands below this mean the wheel stays still. */
  public static final double DEADZONE = 0.1;
  /** Real motor power when spinning on the spot, in every speed mode. */
  public static final double SPIN_POWER = 0.65;
  /** Spin power added per second while the line is not found. */
  public static final double SPIN_RAMP_PER_S = 0.15;
  /** Spin power limit, so the camera can still see the line. */
  public static final double SPIN_MAX_POWER = 0.85;

  private MotorPower() {}

  /** Extra spin power after spinning this long, up to full. */
  public static double spinRamp(long spinMs) {
    return Math.min(SPIN_MAX_POWER - SPIN_POWER, SPIN_RAMP_PER_S * Math.max(0, spinMs) / 1000.0);
  }

  /** multiplier is the speed mode value (0-255); boost 0-1; spin uses SPIN_POWER. */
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

  // Maps DEADZONE..1 onto floor..1; smaller values stop the wheel.
  static double lift(double value, double floor) {
    double a = Math.min(1, Math.abs(value));
    if (a < DEADZONE) return 0;
    double t = (a - DEADZONE) / (1 - DEADZONE);
    return Math.signum(value) * (floor + (1 - floor) * t);
  }
}
