package org.openbot.app.robot.lineFollower;

/** Mean and spread of HSV pixels (OpenCV units). Hue uses a circular mean so red works. */
public final class HsvStats {
  /** Below this mean saturation the colour is treated as black, grey or white. */
  public static final double CHROMA_MIN_SATURATION = 60;

  public final double meanH;
  public final double meanS;
  public final double meanV;
  public final double stdH;
  public final double stdS;
  public final double stdV;
  public final int count;

  public HsvStats(
      double meanH, double meanS, double meanV, double stdH, double stdS, double stdV, int count) {
    this.meanH = meanH;
    this.meanS = meanS;
    this.meanV = meanV;
    this.stdH = stdH;
    this.stdS = stdS;
    this.stdV = stdV;
    this.count = count;
  }

  public boolean isChromatic() {
    return meanS >= CHROMA_MIN_SATURATION;
  }

  public String toCsv() {
    return meanH + "," + meanS + "," + meanV + "," + stdH + "," + stdS + "," + stdV + "," + count;
  }

  /** Returns null when the text is missing or broken. */
  public static HsvStats fromCsv(String csv) {
    if (csv == null) return null;
    String[] p = csv.split(",");
    if (p.length != 7) return null;
    try {
      return new HsvStats(
          Double.parseDouble(p[0]),
          Double.parseDouble(p[1]),
          Double.parseDouble(p[2]),
          Double.parseDouble(p[3]),
          Double.parseDouble(p[4]),
          Double.parseDouble(p[5]),
          Integer.parseInt(p[6]));
    } catch (NumberFormatException e) {
      return null;
    }
  }

  /** Builds stats from packed H,S,V bytes; returns null when there are no pixels. */
  public static HsvStats fromPixels(byte[] hsv, int pixelCount) {
    if (pixelCount <= 0) return null;
    double sumSin = 0, sumCos = 0, sumS = 0, sumV = 0, sumS2 = 0, sumV2 = 0;
    for (int i = 0; i < pixelCount; i++) {
      double angle = Math.toRadians((hsv[3 * i] & 0xFF) * 2.0);
      int s = hsv[3 * i + 1] & 0xFF;
      int v = hsv[3 * i + 2] & 0xFF;
      sumSin += Math.sin(angle);
      sumCos += Math.cos(angle);
      sumS += s;
      sumV += v;
      sumS2 += (double) s * s;
      sumV2 += (double) v * v;
    }
    double n = pixelCount;
    double meanAngle = Math.atan2(sumSin / n, sumCos / n);
    double meanH = (Math.toDegrees(meanAngle) + 360) % 360 / 2.0;
    double r = Math.min(1, Math.hypot(sumSin / n, sumCos / n));
    double stdH = r <= 1e-9 ? 90 : Math.toDegrees(Math.sqrt(-2 * Math.log(r))) / 2.0;
    double meanS = sumS / n;
    double meanV = sumV / n;
    double stdS = Math.sqrt(Math.max(0, sumS2 / n - meanS * meanS));
    double stdV = Math.sqrt(Math.max(0, sumV2 / n - meanV * meanV));
    return new HsvStats(meanH, meanS, meanV, Math.min(90, stdH), stdS, stdV, pixelCount);
  }
}
