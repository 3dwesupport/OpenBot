package org.openbot.app.robot.lineFollower;

/** One frame's tracking output. Immutable, safe to pass to the UI thread. */
public final class LineTrackingResult {
  public enum Direction {
    LEFT,
    STRAIGHT,
    RIGHT
  }

  /** Angles within this many degrees count as straight. */
  public static final double STRAIGHT_DEG = 10;

  public final boolean detected;
  public final boolean[] roiFound;
  /** Centroids in image pixels per ROI (0 = bottom); NaN when not found. */
  public final float[] centroidX;

  public final float[] centroidY;
  /** Line offset at the lowest found ROI, -100 (left) to +100 (right). */
  public final double positionPct;
  /** Line heading on the floor, -90 (left) to +90 (right), 0 = straight ahead. */
  public final double angleDeg;
  /** Upper segment angle minus lower segment angle; NaN with fewer than 3 ROIs. */
  public final double curveDeg;
  /** positionPct / 100, -1 to 1. */
  public final double normalizedError;

  public final double confidence;
  public final long timestampMs;

  public LineTrackingResult(
      boolean detected,
      boolean[] roiFound,
      float[] centroidX,
      float[] centroidY,
      double positionPct,
      double angleDeg,
      double curveDeg,
      double confidence,
      long timestampMs) {
    this.detected = detected;
    this.roiFound = roiFound;
    this.centroidX = centroidX;
    this.centroidY = centroidY;
    this.positionPct = positionPct;
    this.angleDeg = angleDeg;
    this.curveDeg = curveDeg;
    this.normalizedError = positionPct / 100.0;
    this.confidence = confidence;
    this.timestampMs = timestampMs;
  }

  public Direction direction() {
    if (angleDeg > STRAIGHT_DEG) return Direction.RIGHT;
    if (angleDeg < -STRAIGHT_DEG) return Direction.LEFT;
    return Direction.STRAIGHT;
  }

  public int foundCount() {
    int n = 0;
    for (boolean found : roiFound) if (found) n++;
    return n;
  }
}
