package org.openbot.app.robot.lineFollower;

/** PID with anti-windup, smoothed derivative and real time steps. */
public class PidController {
  /** Longest time step used; longer gaps (stalls) are clamped. */
  public static final double MAX_DT_S = 0.2;

  private double kp;
  private double ki;
  private double kd;
  private double outputLimit = 1;
  // 0 = no smoothing, close to 1 = heavy smoothing of the derivative.
  private double derivativeSmoothing = 0.5;

  private double integral;
  private double previousError;
  private double derivative;
  private long previousTimeMs;
  private boolean hasPrevious;
  private double lastOutput;

  public PidController(double kp, double ki, double kd) {
    setGains(kp, ki, kd);
  }

  public void setGains(double kp, double ki, double kd) {
    this.kp = Math.max(0, kp);
    this.ki = Math.max(0, ki);
    this.kd = Math.max(0, kd);
  }

  public void setOutputLimit(double outputLimit) {
    this.outputLimit = Math.abs(outputLimit);
  }

  public void setDerivativeSmoothing(double smoothing) {
    this.derivativeSmoothing = Math.max(0, Math.min(0.95, smoothing));
  }

  public void reset() {
    integral = 0;
    derivative = 0;
    hasPrevious = false;
    lastOutput = 0;
  }

  public double getIntegral() {
    return integral;
  }

  /** Returns the output clamped to the output limit. */
  public double update(double error, long timeMs) {
    if (!hasPrevious) {
      hasPrevious = true;
      previousError = error;
      previousTimeMs = timeMs;
      lastOutput = clamp(kp * error);
      return lastOutput;
    }
    double dt = (timeMs - previousTimeMs) / 1000.0;
    if (dt <= 0) return lastOutput;
    dt = Math.min(dt, MAX_DT_S);

    double rawDerivative = (error - previousError) / dt;
    derivative = derivativeSmoothing * derivative + (1 - derivativeSmoothing) * rawDerivative;

    double unclamped = kp * error + ki * (integral + error * dt) + kd * derivative;
    // Anti-windup: stop integrating while the output is saturated in the same direction.
    boolean saturated =
        Math.abs(unclamped) > outputLimit && Math.signum(unclamped) == Math.signum(error);
    if (!saturated && ki > 0) {
      double limit = outputLimit / ki;
      integral = Math.max(-limit, Math.min(limit, integral + error * dt));
    }

    previousError = error;
    previousTimeMs = timeMs;
    lastOutput = clamp(kp * error + ki * integral + kd * derivative);
    return lastOutput;
  }

  private double clamp(double value) {
    return Math.max(-outputLimit, Math.min(outputLimit, value));
  }
}
