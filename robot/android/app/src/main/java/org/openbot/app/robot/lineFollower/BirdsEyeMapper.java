package org.openbot.app.robot.lineFollower;

/** Projects image pixels onto the floor using the camera tilt (pinhole model). */
public final class BirdsEyeMapper {
  /** Typical horizontal field of view of a phone main camera in landscape. */
  public static final double DEFAULT_HFOV_DEG = 65;
  /** Camera height in cm; only scales distances, angles do not depend on it. */
  public static final double DEFAULT_HEIGHT_CM = 15;

  private final boolean lookingDown;
  private final double cx;
  private final double cy;
  private final double focal;
  private final double sinPitch;
  private final double cosPitch;
  private final double height;
  private final int imageHeight;

  public BirdsEyeMapper(
      int imageWidth, int imageHeight, double hfovDeg, double tiltDownDeg, boolean lookingDown) {
    this.lookingDown = lookingDown;
    this.imageHeight = imageHeight;
    cx = (imageWidth - 1) / 2.0;
    cy = (imageHeight - 1) / 2.0;
    focal = (imageWidth / 2.0) / Math.tan(Math.toRadians(hfovDeg) / 2);
    sinPitch = Math.sin(Math.toRadians(tiltDownDeg));
    cosPitch = Math.cos(Math.toRadians(tiltDownDeg));
    height = DEFAULT_HEIGHT_CM;
  }

  /** Writes {lateral, forward} into out; false when the pixel is above the horizon. */
  public boolean toGround(double u, double v, double[] out) {
    if (lookingDown) {
      out[0] = u - cx;
      out[1] = imageHeight - 1 - v;
      return true;
    }
    double dx = (u - cx) / focal;
    double dy = (v - cy) / focal;
    // Camera ray rotated by the downward pitch; y points down, z forward.
    double down = dy * cosPitch + sinPitch;
    double forward = -dy * sinPitch + cosPitch;
    if (down <= 1e-6) return false;
    double t = height / down;
    out[0] = t * dx;
    out[1] = t * forward;
    return true;
  }
}
