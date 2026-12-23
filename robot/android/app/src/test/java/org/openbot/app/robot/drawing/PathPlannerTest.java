package org.openbot.app.robot.drawing;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import org.junit.Test;

public class PathPlannerTest {

  private static final float METERS_PER_PIXEL = 0.001f;

  @Test
  public void tap_hasNoPath() {
    List<PathPoint> tap = points(new PathPoint(100, 100));

    assertTrue(PathPlanner.plan(tap, METERS_PER_PIXEL).isEmpty());
  }

  @Test
  public void shortStroke_hasNoPath() {
    List<PathPoint> stroke = straightLine(100, 100, 100, 0, 5);

    assertTrue(PathPlanner.plan(stroke, METERS_PER_PIXEL).isEmpty());
  }

  @Test
  public void straightStroke_becomesSingleWaypoint() {
    // 500 px up the screen at 1 mm per pixel is 0.5 m forward.
    List<PathPoint> stroke = straightLine(300, 800, 300, 300, 50);

    List<PathPoint> waypoints = PathPlanner.plan(stroke, METERS_PER_PIXEL);

    assertEquals(1, waypoints.size());
    assertEquals(0f, waypoints.get(0).x, 1e-4f);
    assertEquals(0.5f, waypoints.get(0).y, 1e-4f);
  }

  @Test
  public void screenRight_isRobotRight() {
    List<PathPoint> stroke = straightLine(100, 500, 600, 500, 50);

    PathPoint end = PathPlanner.plan(stroke, METERS_PER_PIXEL).get(0);

    assertEquals(0.5f, end.x, 1e-4f);
    assertEquals(0f, end.y, 1e-4f);
  }

  @Test
  public void lShape_keepsTheCorner() {
    List<PathPoint> stroke = straightLine(100, 100, 100, 600, 50);
    stroke.addAll(straightLine(100, 600, 400, 600, 30));

    List<PathPoint> waypoints = PathPlanner.plan(stroke, METERS_PER_PIXEL);

    assertEquals(2, waypoints.size());
    PathPoint corner = waypoints.get(0);
    assertEquals(0f, corner.x, 1e-4f);
    assertEquals(-0.5f, corner.y, 1e-4f);
    PathPoint end = waypoints.get(1);
    assertEquals(0.3f, end.x, 1e-4f);
    assertEquals(-0.5f, end.y, 1e-4f);
  }

  @Test
  public void circle_keepsItsShape() {
    float radiusPx = 250;
    List<PathPoint> stroke = new ArrayList<>();
    for (int degrees = 0; degrees <= 360; degrees += 2) {
      double angle = Math.toRadians(degrees);
      stroke.add(
          new PathPoint(
              (float) (500 + radiusPx * Math.cos(angle)),
              (float) (500 + radiusPx * Math.sin(angle))));
    }

    List<PathPoint> waypoints = PathPlanner.plan(stroke, METERS_PER_PIXEL);

    assertTrue(
        "circle should be reduced to far fewer points", waypoints.size() < stroke.size() / 3);
    assertTrue("circle needs enough points to look round", waypoints.size() >= 8);
    // The stroke starts at the circle's right edge, so its center is one radius to the left.
    PathPoint center = new PathPoint(-radiusPx * METERS_PER_PIXEL, 0f);
    for (PathPoint waypoint : waypoints) {
      assertEquals(radiusPx * METERS_PER_PIXEL, center.distanceTo(waypoint), 0.005f);
    }
  }

  @Test
  public void startHeading_isWhereTheLineStarts() {
    assertEquals(0, startDegrees(straightLine(500, 500, 500, 100, 50)), 0.1);
    assertEquals(90, startDegrees(straightLine(500, 500, 900, 500, 50)), 0.1);
    assertEquals(-90, startDegrees(straightLine(500, 500, 100, 500, 50)), 0.1);
    assertEquals(180, Math.abs(startDegrees(straightLine(500, 500, 500, 900, 50))), 0.1);
  }

  @Test
  public void startHeading_ignoresTheRestOfTheLine() {
    // Only two points for the first part, like in a fast stroke.
    List<PathPoint> stroke =
        points(new PathPoint(100, 600), new PathPoint(400, 600), new PathPoint(400, 100));

    assertEquals(90, startDegrees(stroke), 0.1);
  }

  @Test
  public void startHeading_ignoresAShakyStart() {
    List<PathPoint> stroke = points(new PathPoint(500, 800), new PathPoint(510, 800));
    stroke.addAll(straightLine(510, 800, 510, 300, 50));

    assertEquals(0, startDegrees(stroke), 10);
  }

  @Test
  public void startHeading_withoutALine_isUp() {
    assertEquals(0, startDegrees(points()), 0);
    assertEquals(0, startDegrees(points(new PathPoint(100, 100))), 0);
  }

  private static double startDegrees(List<PathPoint> stroke) {
    return Math.toDegrees(PathPlanner.startHeading(stroke, METERS_PER_PIXEL));
  }

  private static List<PathPoint> points(PathPoint... points) {
    List<PathPoint> list = new ArrayList<>();
    for (PathPoint point : points) list.add(point);
    return list;
  }

  private static List<PathPoint> straightLine(
      float fromX, float fromY, float toX, float toY, int steps) {
    List<PathPoint> line = new ArrayList<>();
    for (int i = 0; i <= steps; i++) {
      float t = (float) i / steps;
      line.add(new PathPoint(fromX + t * (toX - fromX), fromY + t * (toY - fromY)));
    }
    return line;
  }

  @Test
  public void drivingLength_countsFromTheStart() {
    List<PathPoint> waypoints = Arrays.asList(new PathPoint(0f, 1f), new PathPoint(2f, 1f));
    assertEquals(3f, PathPlanner.drivingLength(waypoints), 0.001f);
    assertEquals(0f, PathPlanner.drivingLength(Collections.emptyList()), 0.001f);
  }
}
