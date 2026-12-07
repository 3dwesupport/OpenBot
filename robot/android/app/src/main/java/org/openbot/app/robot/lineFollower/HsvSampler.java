package org.openbot.app.robot.lineFollower;

import org.opencv.core.Mat;
import org.opencv.core.Rect;
import org.opencv.imgproc.Imgproc;

/** Samples line HSV around a tapped point and floor HSV from the same row band. */
public final class HsvSampler {
  public static final class Samples {
    public final HsvStats line;
    public final HsvStats floor;

    Samples(HsvStats line, HsvStats floor) {
      this.line = line;
      this.floor = floor;
    }
  }

  private HsvSampler() {}

  /** Returns null when the point is too close to the image border to sample. */
  public static Samples sample(Mat rgba, int x, int y) {
    int width = rgba.cols();
    int height = rgba.rows();
    int half = Math.max(2, width / 64);
    if (x < half || y < half || x >= width - half || y >= height - half) return null;

    int bandHeight = 2 * half + 1;
    Rect band = new Rect(0, y - half, width, bandHeight);
    Mat sub = rgba.submat(band);
    Mat rgb = new Mat();
    Mat hsv = new Mat();
    try {
      Imgproc.cvtColor(sub, rgb, Imgproc.COLOR_RGBA2RGB);
      Imgproc.cvtColor(rgb, hsv, Imgproc.COLOR_RGB2HSV);
      byte[] all = new byte[width * bandHeight * 3];
      hsv.get(0, 0, all);

      // Line: small square at the tap. Floor: band pixels well away from the tap.
      int floorGap = 4 * half;
      byte[] line = new byte[bandHeight * bandHeight * 3];
      byte[] floor = new byte[all.length];
      int lineCount = 0;
      int floorCount = 0;
      for (int row = 0; row < bandHeight; row++) {
        for (int col = 0; col < width; col++) {
          int src = 3 * (row * width + col);
          int dx = Math.abs(col - x);
          if (dx <= half) {
            System.arraycopy(all, src, line, 3 * lineCount++, 3);
          } else if (dx > floorGap) {
            System.arraycopy(all, src, floor, 3 * floorCount++, 3);
          }
        }
      }
      HsvStats lineStats = HsvStats.fromPixels(line, lineCount);
      HsvStats floorStats = HsvStats.fromPixels(floor, floorCount);
      if (lineStats == null || floorStats == null) return null;
      return new Samples(lineStats, floorStats);
    } finally {
      sub.release();
      rgb.release();
      hsv.release();
    }
  }
}
