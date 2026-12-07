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
  /** Blobs wider than this share of the image are floor or glare, not a line. */
  public static final double MAX_BLOB_WIDTH = 0.6;
  /** Contour area must fill at least this share of its bounding box. */
  public static final double MIN_FILL = 0.15;

  private DetectionMode mode = DetectionMode.COLOR;
  private HsvRange range = ColorPreset.BLACK.getRange();
  private boolean darkLine = true;
  private int blurSize = 5;
  private Size blurKernel = new Size(5, 5);
  private int morphSize = 3;
  private int contrastBlockSize = 51;
  private double contrastOffset = 12;

  // Buffers are reused every frame to avoid allocations.
  private final Mat rgb = new Mat();
  private final Mat blurred = new Mat();
  private final Mat hsv = new Mat();
  private final Mat gray = new Mat();
  private final Mat mask = new Mat();
  private final Mat maskB = new Mat();
  private final Mat hierarchy = new Mat();
  private final List<MatOfPoint> contours = new ArrayList<>();
  private Mat kernel;
  private Scalar lowerA;
  private Scalar upperA;
  private Scalar lowerB;
  private Scalar upperB;

  public LineDetector() {
    updateBounds();
    updateKernel();
  }

  public void setMode(DetectionMode mode) {
    this.mode = mode;
  }

  public DetectionMode getMode() {
    return mode;
  }

  public void setRange(HsvRange range) {
    this.range = range;
    updateBounds();
  }

  public HsvRange getRange() {
    return range;
  }

  public void setDarkLine(boolean darkLine) {
    this.darkLine = darkLine;
  }

  public void setBlurSize(int blurSize) {
    this.blurSize = toOdd(Math.max(1, blurSize));
    this.blurKernel = new Size(this.blurSize, this.blurSize);
  }

  public void setMorphSize(int morphSize) {
    this.morphSize = Math.max(1, morphSize);
    updateKernel();
  }

  public void setContrastBlockSize(int blockSize) {
    this.contrastBlockSize = toOdd(Math.max(3, blockSize));
  }

  /** How much darker (or brighter) than the nearby floor a pixel must be, 0-255. */
  public void setContrastOffset(double offset) {
    this.contrastOffset = Math.max(0, offset);
  }

  /** Returns the internal mask; valid until the next call or release(). */
  public Mat detect(Mat rgba) {
    Imgproc.cvtColor(rgba, rgb, Imgproc.COLOR_RGBA2RGB);
    if (blurSize > 1) {
      Imgproc.GaussianBlur(rgb, blurred, blurKernel, 0);
    } else {
      rgb.copyTo(blurred);
    }
    if (mode == DetectionMode.CONTRAST) contrastMask();
    else colorMask();
    Imgproc.morphologyEx(mask, mask, Imgproc.MORPH_OPEN, kernel);
    Imgproc.morphologyEx(mask, mask, Imgproc.MORPH_CLOSE, kernel);
    return mask;
  }

  /** Share of mask pixels marked as line, 0-1. */
  public double coverage() {
    if (mask.empty()) return 0;
    return Core.countNonZero(mask) / (double) mask.total();
  }

  /** Finds line blobs per ROI, skipping small, too wide or hollow ones (floor, glare). */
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
          out.add(roi, cx, cy, (float) area, box.width);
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
    gray.release();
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

  private void contrastMask() {
    Imgproc.cvtColor(blurred, gray, Imgproc.COLOR_RGB2GRAY);
    // Local threshold copes with shadows and uneven light.
    int type = darkLine ? Imgproc.THRESH_BINARY_INV : Imgproc.THRESH_BINARY;
    double offset = darkLine ? contrastOffset : -contrastOffset;
    Imgproc.adaptiveThreshold(
        gray, mask, 255, Imgproc.ADAPTIVE_THRESH_MEAN_C, type, contrastBlockSize, offset);
  }

  private void updateBounds() {
    lowerA = new Scalar(range.lowerA());
    upperA = new Scalar(range.upperA());
    lowerB = new Scalar(range.lowerB());
    upperB = new Scalar(range.upperB());
  }

  private void updateKernel() {
    if (kernel != null) kernel.release();
    kernel = Imgproc.getStructuringElement(Imgproc.MORPH_ELLIPSE, new Size(morphSize, morphSize));
  }

  static int toOdd(int value) {
    return value % 2 == 0 ? value + 1 : value;
  }
}
