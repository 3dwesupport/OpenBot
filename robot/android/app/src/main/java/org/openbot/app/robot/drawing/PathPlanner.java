package org.openbot.app.robot.drawing;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Deque;
import java.util.List;

/** Turns a finger stroke into the waypoints the robot drives through. */
public final class PathPlanner {

  /** Stroke points closer than this to the simplified line are dropped. */
  static final float SIMPLIFY_TOLERANCE_M = 0.02f;

  /** Anything shorter is a tap, not a drawing. */
  static final float MIN_PATH_LENGTH_M = 0.20f;

  /** The start direction is taken from this much of the line, so a shaky start doesn't matter. */
  static final float START_DIRECTION_M = 0.10f;

  private PathPlanner() {}

  /**
   * The direction the line starts in, which is where the robot has to face.
   *
   * @return radians to the right of screen up
   */
  static float startHeading(List<PathPoint> strokePx, float metersPerPixel) {
    if (strokePx.size() < 2) return 0f;

    PathPoint origin = strokePx.get(0);
    PathPoint ahead = origin;
    float remaining = START_DIRECTION_M / metersPerPixel;
    for (int i = 1; i < strokePx.size() && remaining > 0f; i++) {
      PathPoint next = strokePx.get(i);
      float step = ahead.distanceTo(next);
      if (step == 0f) continue;
      // Fast strokes have few points, so stop in between them.
      float t = Math.min(1f, remaining / step);
      ahead = new PathPoint(ahead.x + t * (next.x - ahead.x), ahead.y + t * (next.y - ahead.y));
      remaining -= step;
    }
    return (float) Math.atan2(ahead.x - origin.x, origin.y - ahead.y);
  }

  /**
   * @param strokePx touch points in view pixels, in drawing order
   * @param metersPerPixel real-world size of one pixel of the drawing area
   * @return waypoints in meters relative to the first stroke point, x to the right and y forward
   *     (screen up), without the start itself; empty if the stroke is too short to drive
   */
  public static List<PathPoint> plan(List<PathPoint> strokePx, float metersPerPixel) {
    if (strokePx.size() < 2) return Collections.emptyList();

    PathPoint origin = strokePx.get(0);
    List<PathPoint> stroke = new ArrayList<>(strokePx.size());
    for (PathPoint point : strokePx) {
      stroke.add(
          new PathPoint(
              (point.x - origin.x) * metersPerPixel, (origin.y - point.y) * metersPerPixel));
    }

    List<PathPoint> simplified = simplify(stroke, SIMPLIFY_TOLERANCE_M);
    if (length(simplified) < MIN_PATH_LENGTH_M) return Collections.emptyList();
    return simplified.subList(1, simplified.size());
  }

  /** Ramer-Douglas-Peucker. Iterative, since a long stroke can have thousands of points. */
  private static List<PathPoint> simplify(List<PathPoint> points, float tolerance) {
    boolean[] keep = new boolean[points.size()];
    keep[0] = true;
    keep[points.size() - 1] = true;

    Deque<int[]> ranges = new ArrayDeque<>();
    ranges.push(new int[] {0, points.size() - 1});
    while (!ranges.isEmpty()) {
      int[] range = ranges.pop();
      int farthest = -1;
      float farthestDistance = tolerance;
      for (int i = range[0] + 1; i < range[1]; i++) {
        float distance =
            distanceToSegment(points.get(i), points.get(range[0]), points.get(range[1]));
        if (distance > farthestDistance) {
          farthest = i;
          farthestDistance = distance;
        }
      }
      if (farthest >= 0) {
        keep[farthest] = true;
        ranges.push(new int[] {range[0], farthest});
        ranges.push(new int[] {farthest, range[1]});
      }
    }

    List<PathPoint> simplified = new ArrayList<>();
    for (int i = 0; i < points.size(); i++) {
      if (keep[i]) simplified.add(points.get(i));
    }
    return simplified;
  }

  private static float distanceToSegment(PathPoint point, PathPoint start, PathPoint end) {
    float dx = end.x - start.x;
    float dy = end.y - start.y;
    float lengthSquared = dx * dx + dy * dy;
    if (lengthSquared == 0f) return point.distanceTo(start);

    float t = ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared;
    t = Math.max(0f, Math.min(1f, t));
    return point.distanceTo(new PathPoint(start.x + t * dx, start.y + t * dy));
  }

  // In meters, from the start through all the waypoints.
  static float drivingLength(List<PathPoint> waypoints) {
    if (waypoints.isEmpty()) return 0f;
    return new PathPoint(0f, 0f).distanceTo(waypoints.get(0)) + length(waypoints);
  }

  private static float length(List<PathPoint> points) {
    float length = 0f;
    for (int i = 1; i < points.size(); i++) {
      length += points.get(i - 1).distanceTo(points.get(i));
    }
    return length;
  }
}
