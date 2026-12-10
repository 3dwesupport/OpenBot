package org.openbot.app.robot.lineFollower;

import java.util.ArrayList;
import java.util.List;
import org.opencv.core.Core;
import org.opencv.core.Mat;
import org.opencv.core.MatOfPoint;
import org.opencv.core.Rect;
import org.opencv.core.Scalar;
import org.opencv.core.Size;
import org.opencv.imgproc.Imgproc;
import org.opencv.imgproc.Moments;

/** Turns an RGBA frame into a line mask (255 = line). Not thread safe. */
public class LineDetector {
  /** Blobs wider than this share of the image are not a line. */
  public static final double MAX_BLOB_WIDTH = 0.6;
  /** Minimum share of its bounding box a contour must fill. */
  public static final double MIN_FILL = 0.15;

  private static final Size BLUR_KERNEL = new Size(5, 5);

  private HsvRange range = ColorPreset.BLACK.getRange();

  // Buffers are reused every frame.
  private final Mat rgb = new Mat();
  private final Mat blurred = new Mat();
  private final Mat hsv = new Mat();
  private final Mat mask = new Mat();
  private final Mat maskB = new Mat();
  private final Mat hierarchy = new Mat();
  private final List<MatOfPoint> contours = new ArrayList<>();
  private final Mat kernel = Imgproc.getStructuringElement(Imgproc.MORPH_ELLIPSE, new Size(3, 3));
  private Scalar lowerA;
  private Scalar upperA;
  private Scalar lowerB;
  private Scalar upperB;

  public LineDetector() {
    updateBounds();
  }

  public void setRange(HsvRange range) {
    this.range = range;
    updateBounds();
  }

  /** Internal mask; valid until the next call or release(). */
  public Mat detect(Mat rgba) {
    Imgproc.cvtColor(rgba, rgb, Imgproc.COLOR_RGBA2RGB);
    Imgproc.GaussianBlur(rgb, blurred, BLUR_KERNEL, 0);
    colorMask();
    Imgproc.morphologyEx(mask, mask, Imgproc.MORPH_OPEN, kernel);
    Imgproc.morphologyEx(mask, mask, Imgproc.MORPH_CLOSE, kernel);
    return mask;
  }

  /** Share of mask pixels marked as line, 0-1. */
  public double coverage() {
    if (mask.empty()) return 0;
    return Core.countNonZero(mask) / (double) mask.total();
  }

  /** Finds line blobs per ROI, skipping small, wide or hollow ones. */
  public void findCandidates(int[] roiTop, int[] roiBottom, double minArea, LineCandidates out) {
    out.clear(mask.cols(), mask.rows());
    double maxWidth = MAX_BLOB_WIDTH * mask.cols();
    for (int roi = 0; roi < LineCandidates.ROI_COUNT; roi++) {
      int top = Math.max(0, roiTop[roi]);
      int bottom = Math.min(mask.rows(), roiBottom[roi]);
      if (bottom - top < 2) continue;
      Mat band = mask.submat(top, bottom, 0, mask.cols());
      contours.clear();
      Imgproc.findContours(
          band, contours, hierarchy, Imgproc.RETR_EXTERNAL, Imgproc.CHAIN_APPROX_SIMPLE);
      for (MatOfPoint contour : contours) {
        double area = Imgproc.contourArea(contour);
        Rect box = Imgproc.boundingRect(contour);
        boolean solid = area >= MIN_FILL * box.width * box.height;
        if (area >= minArea && box.width <= maxWidth && solid) {
          Moments m = Imgproc.moments(contour);
          float cx = (float) (m.m00 > 0 ? m.m10 / m.m00 : box.x + box.width / 2.0);
          float cy = (float) (m.m00 > 0 ? m.m01 / m.m00 : box.y + box.height / 2.0) + top;
          // First contour point lies on the blob.
          double[] seed = contour.get(0, 0);
          out.add(roi, cx, cy, (float) area, box.width, (int) seed[0], (int) seed[1] + top);
        }
        contour.release();
      }
      band.release();
    }
  }

  public void release() {
    rgb.release();
    blurred.release();
    hsv.release();
    mask.release();
    maskB.release();
    hierarchy.release();
    kernel.release();
  }

  private void colorMask() {
    Imgproc.cvtColor(blurred, hsv, Imgproc.COLOR_RGB2HSV);
    Core.inRange(hsv, lowerA, upperA, mask);
    if (range.wrapsHue()) {
      Core.inRange(hsv, lowerB, upperB, maskB);
      Core.bitwise_or(mask, maskB, mask);
    }
  }

  private void updateBounds() {
    lowerA = new Scalar(range.lowerA());
    upperA = new Scalar(range.upperA());
    lowerB = new Scalar(range.lowerB());
    upperB = new Scalar(range.upperB());
  }
}
