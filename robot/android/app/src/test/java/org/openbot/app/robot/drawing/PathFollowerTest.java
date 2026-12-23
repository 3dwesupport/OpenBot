package org.openbot.app.robot.drawing;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import org.junit.Test;
import org.openbot.app.robot.vehicle.Control;

public class PathFollowerTest {

  private static final float MAX_SPEED = 0.6f;

  private static final float METERS_PER_PIXEL = 0.002f;

  @Test(expected = IllegalArgumentException.class)
  public void noWaypoints_isRejected() {
    new PathFollower(Arrays.<PathPoint>asList(), MAX_SPEED);
  }

  @Test
  public void targetStraightAhead_drivesStraight() {
    PathFollower follower = followerFor(new PathPoint(0f, 1f));

    Control control = follower.update(0f, 0f, 0f);

    assertEquals(control.getLeft(), control.getRight(), 1e-4f);
    assertTrue(control.getLeft() > 0f);
  }

  @Test
  public void targetToTheRight_leftWheelFaster() {
    PathFollower follower = followerFor(new PathPoint(1f, 1f));

    Control control = follower.update(0f, 0f, 0f);

    assertTrue(control.getLeft() > control.getRight());
  }

  @Test
  public void targetBehind_rotatesInPlace() {
    PathFollower follower = followerFor(new PathPoint(0.2f, -1f));

    Control control = follower.update(0f, 0f, 0f);

    assertTrue(control.getLeft() > 0f);
    assertEquals(control.getLeft(), -control.getRight(), 1e-4f);
  }

  @Test
  public void reachingLastWaypoint_finishesAndStops() {
    PathFollower follower = followerFor(new PathPoint(0f, 1f));

    Control control = follower.update(0f, 0.97f, 0f);

    assertEquals(PathFollower.Status.FINISHED, follower.getStatus());
    assertEquals(0f, control.getLeft(), 0f);
    assertEquals(0f, control.getRight(), 0f);
  }

  @Test
  public void drivingPastAWaypoint_counts_asReaching() {
    PathFollower follower = followerFor(new PathPoint(0f, 1f), new PathPoint(1f, 1f));

    // 15 cm to the side of the corner, but already beyond it along the first segment.
    follower.update(-0.15f, 1.02f, 0f);

    Control control = follower.update(-0.15f, 1.02f, 0f);
    assertEquals(PathFollower.Status.FOLLOWING, follower.getStatus());
    assertTrue("now heads for the second waypoint", control.getLeft() > control.getRight());
  }

  @Test
  public void drivingAwayFromTarget_isOffCourse() {
    PathFollower follower = followerFor(new PathPoint(0f, 2f));
    follower.update(0f, 1f, 0f);

    Control control = follower.update(0f, 0.5f, 0f);

    assertEquals(PathFollower.Status.OFF_COURSE, follower.getStatus());
    assertEquals(0f, control.getLeft(), 0f);
    assertEquals(0f, control.getRight(), 0f);
  }

  @Test
  public void staysStopped_afterFinishing() {
    PathFollower follower = followerFor(new PathPoint(0f, 1f));
    follower.update(0f, 1f, 0f);

    Control control = follower.update(0f, 0f, 0f);

    assertEquals(PathFollower.Status.FINISHED, follower.getStatus());
    assertEquals(0f, control.getLeft(), 0f);
  }

  @Test
  public void stuckInPlace_pushesHarderAndHarder() {
    PathFollower follower = followerFor(new PathPoint(0.2f, -1f));
    float firstPush = Math.abs(follower.update(0f, 0f, 0f).getLeft());

    float lastPush = 0f;
    for (int update = 0; update < 60; update++) {
      lastPush = Math.abs(follower.update(0f, 0f, 0f).getLeft());
    }

    assertTrue("should push harder when nothing moves", lastPush > firstPush + 0.2f);
    assertTrue(lastPush <= 1f);
  }

  @Test
  public void neverMoving_isStuck() {
    PathFollower follower = followerFor(new PathPoint(0f, 1f));

    Control control = updateInPlace(follower, 150);

    assertEquals(PathFollower.Status.STUCK, follower.getStatus());
    assertEquals(0f, control.getLeft(), 0f);
    assertEquals(0f, control.getRight(), 0f);
  }

  @Test
  public void spinningAroundWithoutProgress_isStuck() {
    PathFollower follower = followerFor(new PathPoint(0f, 1f));

    for (int update = 0; update < 310; update++) {
      follower.update(0f, 0f, 0.1f * update);
    }

    assertEquals(PathFollower.Status.STUCK, follower.getStatus());
  }

  @Test
  public void pausing_doesNotCountAsStuck() {
    PathFollower follower = followerFor(new PathPoint(0f, 1f));

    for (int pause = 0; pause < 5; pause++) {
      updateInPlace(follower, 50);
      follower.resume();
    }

    assertEquals(PathFollower.Status.FOLLOWING, follower.getStatus());
  }

  @Test
  public void hardTurn_doesNotMakeDrivingFaster() {
    PathFollower follower = new PathFollower(Arrays.asList(new PathPoint(0f, -1f)), 0.4f);
    float turnPush = Math.abs(updateInPlace(follower, 60).getLeft());

    Control driving = follower.update(0f, 0f, (float) Math.PI);

    assertTrue(turnPush > 0.6f);
    assertEquals(0.4f, driving.getLeft(), 1e-3f);
  }

  @Test
  public void farFromTheLine_isOffCourse() {
    PathFollower follower = followerFor(new PathPoint(0f, 3f));
    follower.update(0f, 0f, 0f);

    // Still getting closer to the end, but 35 cm beside the line.
    follower.update(0.35f, 1.5f, 0f);

    assertEquals(PathFollower.Status.OFF_COURSE, follower.getStatus());
  }

  @Test
  public void facingAlongTheLine_drivesStraightOff() {
    PathPoint[] ends = {
      new PathPoint(0f, 1f), new PathPoint(1f, 0f), new PathPoint(-1f, 0f), new PathPoint(0f, -1f)
    };
    for (PathPoint end : ends) {
      Control control = followerFor(end).update(0f, 0f, (float) Math.atan2(end.x, end.y));

      assertTrue(control.getLeft() > 0f);
      assertEquals(control.getLeft(), control.getRight(), 1e-3f);
    }
  }

  private static Control updateInPlace(PathFollower follower, int updates) {
    Control control = null;
    for (int update = 0; update < updates; update++) {
      control = follower.update(0f, 0f, 0f);
    }
    return control;
  }

  @Test
  public void movingRobot_isNotPushedHarder() {
    PathFollower follower = followerFor(new PathPoint(0f, 5f));
    float firstPush = follower.update(0f, 0f, 0f).getLeft();

    float lastPush = 0f;
    for (int update = 1; update <= 100; update++) {
      lastPush = follower.update(0f, update * 0.01f, 0f).getLeft();
    }

    assertEquals(firstPush, lastPush, 1e-4f);
  }

  @Test
  public void driveAnL() {
    assertDrawn(stroke(500, 900, 500, 600, 800, 600));
  }

  /** Both ends of the speed slider. */
  @Test
  public void driveAnL_slowAndFast() {
    assertDrawn(stroke(500, 900, 500, 600, 800, 600), 0.4f);
    assertDrawn(stroke(500, 900, 500, 600, 800, 600), 0.75f);
  }

  @Test
  public void maxSpeed_isUsedOnStraightLines() {
    PathFollower follower = new PathFollower(Arrays.asList(new PathPoint(0f, 1f)), 0.75f);

    assertEquals(0.75f, follower.update(0f, 0f, 0f).getLeft(), 1e-4f);
  }

  @Test
  public void driveASquare_backToTheStart() {
    assertDrawn(stroke(500, 900, 500, 600, 800, 600, 800, 900, 500, 900));
  }

  @Test
  public void driveATriangle() {
    assertDrawn(stroke(500, 900, 800, 900, 650, 600, 500, 900));
  }

  @Test
  public void driveAZigZag() {
    assertDrawn(stroke(500, 900, 700, 800, 500, 700, 700, 600, 500, 500));
  }

  @Test
  public void driveACircle() {
    List<PathPoint> circle = new ArrayList<>();
    for (int degrees = 0; degrees <= 360; degrees += 3) {
      double angle = Math.toRadians(degrees);
      circle.add(
          new PathPoint(
              (float) (500 + 150 * Math.cos(angle)), (float) (900 + 150 * Math.sin(angle))));
    }

    assertDrawn(circle);
  }

  @Test
  public void driveAnSCurve() {
    List<PathPoint> curve = new ArrayList<>();
    for (int y = 900; y >= 500; y -= 4) {
      curve.add(new PathPoint((float) (500 + 120 * Math.sin((900 - y) / 60.0)), y));
    }

    assertDrawn(curve);
  }

  @Test
  public void driveBackwardsAndSideways() {
    // Starts by going down the screen, so the robot first has to turn around.
    assertDrawn(stroke(500, 600, 500, 900, 800, 900));
  }

  /** Plans the stroke, drives it with a robot whose motors need a push, and checks the result. */
  private static void assertDrawn(List<PathPoint> stroke) {
    assertDrawn(stroke, MAX_SPEED);
  }

  private static void assertDrawn(List<PathPoint> stroke, float maxSpeed) {
    List<PathPoint> waypoints = PathPlanner.plan(stroke, METERS_PER_PIXEL);
    SimulatedRobot robot = new SimulatedRobot();
    PathFollower follower = new PathFollower(waypoints, maxSpeed);

    float worstDeviation = 0f;
    int updates = 0;
    while (follower.getStatus() == PathFollower.Status.FOLLOWING && updates++ < 3000) {
      robot.apply(follower.update(robot.x, robot.y, robot.heading));
      worstDeviation = Math.max(worstDeviation, distanceToPath(robot.x, robot.y, waypoints));
    }

    assertEquals("should finish the path", PathFollower.Status.FINISHED, follower.getStatus());
    PathPoint end = waypoints.get(waypoints.size() - 1);
    assertTrue(
        "should end near the last point", new PathPoint(robot.x, robot.y).distanceTo(end) < 0.12f);
    assertTrue("should stay near the line, but was " + worstDeviation, worstDeviation < 0.15f);
  }

  private static float distanceToPath(float x, float y, List<PathPoint> waypoints) {
    PathPoint robot = new PathPoint(x, y);
    PathPoint previous = new PathPoint(0f, 0f);
    float closest = Float.MAX_VALUE;
    for (PathPoint waypoint : waypoints) {
      closest = Math.min(closest, distanceToSegment(robot, previous, waypoint));
      previous = waypoint;
    }
    return closest;
  }

  private static float distanceToSegment(PathPoint point, PathPoint start, PathPoint end) {
    float dx = end.x - start.x;
    float dy = end.y - start.y;
    float lengthSquared = dx * dx + dy * dy;
    float t =
        lengthSquared == 0f
            ? 0f
            : ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared;
    t = Math.max(0f, Math.min(1f, t));
    return point.distanceTo(new PathPoint(start.x + t * dx, start.y + t * dy));
  }

  private static PathFollower followerFor(PathPoint... waypoints) {
    return new PathFollower(Arrays.asList(waypoints), MAX_SPEED);
  }

  /** A straight-edged stroke through the given pixel coordinates, as a finger would draw it. */
  private static List<PathPoint> stroke(float... coordinates) {
    List<PathPoint> stroke = new ArrayList<>();
    for (int i = 0; i + 3 < coordinates.length; i += 2) {
      float fromX = coordinates[i];
      float fromY = coordinates[i + 1];
      float toX = coordinates[i + 2];
      float toY = coordinates[i + 3];
      int steps = (int) (Math.hypot(toX - fromX, toY - fromY) / 4);
      for (int step = 0; step < steps; step++) {
        float t = (float) step / steps;
        stroke.add(new PathPoint(fromX + t * (toX - fromX), fromY + t * (toY - fromY)));
      }
    }
    stroke.add(
        new PathPoint(coordinates[coordinates.length - 2], coordinates[coordinates.length - 1]));
    return stroke;
  }

  /**
   * A differential drive robot at 30 Hz: full control is 0.6 m/s, or 3 rad/s of rotation. Like a
   * real one on a rough floor, a wheel given less than a stiff 0.55 doesn't move at all.
   */
  private static final class SimulatedRobot {
    private static final float STEP_S = 1f / 30f;
    private static final float MAX_SPEED_MPS = 0.6f;
    private static final float MAX_TURN_RAD_PER_S = 3f;
    private static final float MIN_WORKING_COMMAND = 0.55f;

    float x;
    float y;
    float heading;

    void apply(Control control) {
      float left = effective(control.getLeft());
      float right = effective(control.getRight());
      float speed = (left + right) / 2f * MAX_SPEED_MPS;
      float turn = (left - right) / 2f * MAX_TURN_RAD_PER_S;
      heading += turn * STEP_S;
      x += (float) Math.sin(heading) * speed * STEP_S;
      y += (float) Math.cos(heading) * speed * STEP_S;
    }

    private static float effective(float command) {
      return Math.abs(command) < MIN_WORKING_COMMAND ? 0f : command;
    }
  }
}
