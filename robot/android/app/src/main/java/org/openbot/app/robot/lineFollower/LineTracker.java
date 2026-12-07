package org.openbot.app.robot.lineFollower;

import java.util.Arrays;

/** Picks the line blob in each ROI with frame-to-frame continuity and measures the line. */
public class LineTracker {
  /** Largest allowed sideways jump, as a share of the image width. */
  public static final double MAX_JUMP_FRACTION = 0.3;
  /** How long the last line position is remembered after losing it. */
  public static final long MEMORY_MS = 300;

  private static final double[] ROI_WEIGHTS = {0.5, 0.3, 0.2};
  private static final int N = LineCandidates.ROI_COUNT;

  private final float[] lastX = new float[N];
  private long lastSeenMs;
  private boolean hasLast;
  private final double[] ground = new double[2];

  public LineTracker() {
    reset();
  }

  public final void reset() {
    Arrays.fill(lastX, Float.NaN);
    hasLast = false;
  }

  public LineTrackingResult update(LineCandidates c, BirdsEyeMapper mapper, long timestampMs) {
    boolean memory = hasLast && timestampMs - lastSeenMs <= MEMORY_MS;
    float maxJump = (float) (MAX_JUMP_FRACTION * c.imageWidth);
    boolean[] found = new boolean[N];
    float[] xs = new float[N];
    float[] ys = new float[N];
    Arrays.fill(xs, Float.NaN);
    Arrays.fill(ys, Float.NaN);

    for (int i = 0; i < N; i++) {
      float expected;
      boolean hasReference;
      if (i > 0 && found[i - 1]) {
        float slope = i > 1 && found[i - 2] ? xs[i - 1] - xs[i - 2] : 0;
        expected = xs[i - 1] + slope;
        hasReference = true;
      } else if (memory && !Float.isNaN(lastX[i])) {
        expected = lastX[i];
        hasReference = true;
      } else {
        expected = c.imageWidth / 2f;
        hasReference = false;
      }
      int best = nearest(c, i, expected);
      if (best < 0) continue;
      if (hasReference && Math.abs(c.x[i][best] - expected) > maxJump) continue;
      found[i] = true;
      xs[i] = c.x[i][best];
      ys[i] = c.y[i][best];
    }

    boolean detected = found[0] || found[1];
    if (detected) {
      System.arraycopy(xs, 0, lastX, 0, N);
      lastSeenMs = timestampMs;
      hasLast = true;
    }

    double positionPct = 0;
    double confidence = 0;
    for (int i = 0; i < N; i++) {
      if (found[i]) confidence += ROI_WEIGHTS[i];
    }
    for (int i = 0; i < N; i++) {
      if (found[i]) {
        double half = c.imageWidth / 2.0;
        positionPct = clamp((xs[i] - (c.imageWidth - 1) / 2.0) / half * 100, -100, 100);
        break;
      }
    }
    double angleDeg = 0;
    double curveDeg = Double.NaN;
    if (detected) {
      double[][] pts = groundPoints(found, xs, ys, mapper);
      angleDeg = fitAngle(pts);
      if (pts[0] != null && pts[1] != null && pts[2] != null) {
        curveDeg = segmentAngle(pts[1], pts[2]) - segmentAngle(pts[0], pts[1]);
      }
    } else {
      confidence = 0;
    }
    return new LineTrackingResult(
        detected, found, xs, ys, positionPct, angleDeg, curveDeg, confidence, timestampMs);
  }

  private static int nearest(LineCandidates c, int roi, float expected) {
    int best = -1;
    float bestDistance = Float.MAX_VALUE;
    for (int k = 0; k < c.count[roi]; k++) {
      float d = Math.abs(c.x[roi][k] - expected);
      if (d < bestDistance) {
        bestDistance = d;
        best = k;
      }
    }
    return best;
  }

  private double[][] groundPoints(boolean[] found, float[] xs, float[] ys, BirdsEyeMapper mapper) {
    double[][] pts = new double[N][];
    for (int i = 0; i < N; i++) {
      if (found[i] && mapper.toGround(xs[i], ys[i], ground)) {
        pts[i] = new double[] {ground[0], ground[1]};
      }
    }
    return pts;
  }

  /** Least-squares fit of lateral = a + b * forward; returns atan(b) in degrees. */
  static double fitAngle(double[][] pts) {
    int n = 0;
    double sz = 0, sx = 0, szz = 0, szx = 0;
    for (double[] p : pts) {
      if (p == null) continue;
      n++;
      sz += p[1];
      sx += p[0];
      szz += p[1] * p[1];
      szx += p[1] * p[0];
    }
    if (n < 2) return 0;
    double denominator = n * szz - sz * sz;
    if (Math.abs(denominator) < 1e-9) return 0;
    double slope = (n * szx - sz * sx) / denominator;
    return Math.toDegrees(Math.atan(slope));
  }

  private static double segmentAngle(double[] near, double[] far) {
    return Math.toDegrees(Math.atan2(far[0] - near[0], far[1] - near[1]));
  }

  private static double clamp(double value, double min, double max) {
    return Math.max(min, Math.min(max, value));
  }
}
