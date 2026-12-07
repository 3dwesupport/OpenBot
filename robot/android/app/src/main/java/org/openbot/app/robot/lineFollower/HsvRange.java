package org.openbot.app.robot.lineFollower;

/** HSV range in OpenCV units: H 0-179, S and V 0-255. hMin > hMax means the hue wraps (red). */
public final class HsvRange {
  public static final int H_MAX = 179;
  public static final int SV_MAX = 255;

  public final int hMin;
  public final int hMax;
  public final int sMin;
  public final int sMax;
  public final int vMin;
  public final int vMax;

  public HsvRange(int hMin, int hMax, int sMin, int sMax, int vMin, int vMax) {
    this.hMin = clamp(hMin, H_MAX);
    this.hMax = clamp(hMax, H_MAX);
    this.sMin = clamp(Math.min(sMin, sMax), SV_MAX);
    this.sMax = clamp(Math.max(sMin, sMax), SV_MAX);
    this.vMin = clamp(Math.min(vMin, vMax), SV_MAX);
    this.vMax = clamp(Math.max(vMin, vMax), SV_MAX);
  }

  public boolean wrapsHue() {
    return hMin > hMax;
  }

  /** Lower bound of the first range: hMin..179 when wrapping, else hMin..hMax. */
  public double[] lowerA() {
    return new double[] {hMin, sMin, vMin};
  }

  public double[] upperA() {
    return new double[] {wrapsHue() ? H_MAX : hMax, sMax, vMax};
  }

  /** Second range 0..hMax, only used when the hue wraps. */
  public double[] lowerB() {
    return new double[] {0, sMin, vMin};
  }

  public double[] upperB() {
    return new double[] {hMax, sMax, vMax};
  }

  public boolean contains(int h, int s, int v) {
    boolean hueOk = wrapsHue() ? (h >= hMin || h <= hMax) : (h >= hMin && h <= hMax);
    return hueOk && s >= sMin && s <= sMax && v >= vMin && v <= vMax;
  }

  public String toCsv() {
    return hMin + "," + hMax + "," + sMin + "," + sMax + "," + vMin + "," + vMax;
  }

  /** Returns null when the text is missing or broken. */
  public static HsvRange fromCsv(String csv) {
    if (csv == null) return null;
    String[] p = csv.split(",");
    if (p.length != 6) return null;
    try {
      return new HsvRange(
          Integer.parseInt(p[0]),
          Integer.parseInt(p[1]),
          Integer.parseInt(p[2]),
          Integer.parseInt(p[3]),
          Integer.parseInt(p[4]),
          Integer.parseInt(p[5]));
    } catch (NumberFormatException e) {
      return null;
    }
  }

  private static int clamp(int value, int max) {
    return Math.max(0, Math.min(max, value));
  }

  @Override
  public boolean equals(Object o) {
    if (this == o) return true;
    if (!(o instanceof HsvRange)) return false;
    HsvRange r = (HsvRange) o;
    return hMin == r.hMin
        && hMax == r.hMax
        && sMin == r.sMin
        && sMax == r.sMax
        && vMin == r.vMin
        && vMax == r.vMax;
  }

  @Override
  public int hashCode() {
    return ((((hMin * 31 + hMax) * 31 + sMin) * 31 + sMax) * 31 + vMin) * 31 + vMax;
  }

  @Override
  public String toString() {
    return "H " + hMin + "-" + hMax + " S " + sMin + "-" + sMax + " V " + vMin + "-" + vMax;
  }
}
