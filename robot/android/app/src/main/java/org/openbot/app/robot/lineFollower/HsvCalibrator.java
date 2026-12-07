package org.openbot.app.robot.lineFollower;

/** Builds an HSV range and contrast settings from line and floor samples. */
public final class HsvCalibrator {
  /** Smallest line/floor difference (0-255) that still gives a usable mask. */
  public static final double MIN_SEPARATION = 25;

  private HsvCalibrator() {}

  public static final class Result {
    public final HsvRange range;
    public final boolean darkLine;
    public final double contrastOffset;
    public final double separation;

    Result(HsvRange range, boolean darkLine, double contrastOffset, double separation) {
      this.range = range;
      this.darkLine = darkLine;
      this.contrastOffset = contrastOffset;
      this.separation = separation;
    }

    public boolean isUsable() {
      return separation >= MIN_SEPARATION;
    }
  }

  /** Sensitivity 0-100: higher accepts more pixels as line. */
  public static Result calibrate(HsvStats line, HsvStats floor, int sensitivity) {
    double s = Math.max(0, Math.min(100, sensitivity)) / 100.0;
    double k = 1.5 + 2.5 * s;
    // Fraction of the way from the line value toward the floor value used as the cut.
    double f = 0.3 + 0.4 * s;
    boolean darkLine = line.meanV < floor.meanV;
    double deltaV = Math.abs(line.meanV - floor.meanV);
    double deltaS = Math.abs(line.meanS - floor.meanS);

    HsvRange range;
    double separation;
    if (line.isChromatic()) {
      int half = (int) Math.round(clamp(k * line.stdH + 5, 8, 30));
      int hMin = Math.floorMod((int) Math.round(line.meanH) - half, 180);
      int hMax = Math.floorMod((int) Math.round(line.meanH) + half, 180);
      double sMin =
          floor.meanS < line.meanS
              ? cut(line.meanS, floor.meanS, f)
              : line.meanS - k * line.stdS - 20;
      double vMin = line.meanV - k * line.stdV - 30;
      range = new HsvRange(hMin, hMax, round(sMin), 255, round(vMin), 255);
      double hueGap = hueDistance(line.meanH, floor.meanH) * 2;
      separation = floor.isChromatic() ? Math.max(hueGap, deltaS) : Math.max(deltaS, deltaV);
    } else if (darkLine) {
      range = new HsvRange(0, 179, 0, 255, 0, round(cut(line.meanV, floor.meanV, f)));
      separation = deltaV;
    } else {
      double sMax = Math.max(line.meanS + k * line.stdS + 20, 40);
      range = new HsvRange(0, 179, 0, round(sMax), round(cut(line.meanV, floor.meanV, f)), 255);
      separation = deltaV;
    }
    double contrastOffset = clamp(deltaV * (0.6 - 0.4 * s), 5, 80);
    return new Result(range, darkLine, contrastOffset, separation);
  }

  /** Contrast offset for an uncalibrated robot, from sensitivity only. */
  public static double defaultContrastOffset(int sensitivity) {
    double s = Math.max(0, Math.min(100, sensitivity)) / 100.0;
    return 25 - 20 * s;
  }

  static double hueDistance(double a, double b) {
    double d = Math.abs(a - b) % 180;
    return Math.min(d, 180 - d);
  }

  private static double cut(double lineValue, double floorValue, double fraction) {
    return lineValue + (floorValue - lineValue) * fraction;
  }

  private static double clamp(double value, double min, double max) {
    return Math.max(min, Math.min(max, value));
  }

  private static int round(double value) {
    return (int) Math.round(value);
  }
}
