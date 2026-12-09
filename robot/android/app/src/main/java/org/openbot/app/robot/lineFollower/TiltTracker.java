package org.openbot.app.robot.lineFollower;

/**
 * How far the camera looks down (0 = level, 90 = straight at the floor), from the phone's gravity
 * sensor, so the mount can be tilted by hand. Falls back to DEFAULT_DEG until gravity is known.
 */
public class TiltTracker {
  public static final double DEFAULT_DEG = 15;
  // Slow average, so bumps and sudden starts do not move the angle.
  private static final double SMOOTHING = 0.95;

  private double lookDown = Double.NaN;

  /** Gravity values in device axes; z is the share that points out of the screen. */
  public synchronized void onGravity(float x, float y, float z) {
    double n = Math.sqrt(x * x + y * y + z * z);
    if (n < 1e-3) return;
    double share = z / n;
    lookDown = Double.isNaN(lookDown) ? share : SMOOTHING * lookDown + (1 - SMOOTHING) * share;
  }

  /** The back camera looks out of the back of the phone, the front camera out of the screen. */
  public synchronized double tiltDeg(boolean frontCamera) {
    if (Double.isNaN(lookDown)) return DEFAULT_DEG;
    double share = frontCamera ? -lookDown : lookDown;
    return Math.toDegrees(Math.asin(Math.max(0, Math.min(1, share))));
  }
}
