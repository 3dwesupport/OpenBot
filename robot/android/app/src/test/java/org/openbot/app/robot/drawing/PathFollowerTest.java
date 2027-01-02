package org.openbot.app.robot.drawing;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Deque;
import java.util.List;
import org.junit.Test;
import org.openbot.app.robot.vehicle.Control;

public class PathFollowerTest {

  private static final float MAX_SPEED = 0.6f;
  /** Slow, Normal and Fast. */
  private static final float[] SPEEDS = {128 / 255f, 192 / 255f, 1f};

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

    float lastPush = Math.abs(updateInPlace(follower, 60).getLeft());

    assertTrue("should push harder when nothing moves", lastPush > firstPush + 0.2f);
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

  @Test
  public void driveTheDefaultShapes() {
    for (DrawingShape shape : DrawingShape.values()) {
      for (int sizeM : new int[] {1, 5}) {
        List<PathPoint> stroke = new ArrayList<>();
        for (PathPoint point : shape.stroke) {
          float scale = sizeM / METERS_PER_PIXEL;
          stroke.add(new PathPoint(point.x * scale, point.y * scale));
        }
        for (float speed : SPEEDS) assertDrawn(stroke, speed);
      }
    }
  }

  @Test
  public void driveAnL_slowAndFast() {
    assertDrawn(stroke(500, 900, 500, 600, 800, 600), SPEEDS[0]);
    assertDrawn(stroke(500, 900, 500, 600, 800, 600), SPEEDS[2]);
  }

  @Test
  public void maxSpeed_isUsedOnStraightLines() {
    PathFollower follower = new PathFollower(Arrays.asList(new PathPoint(0f, 1f)), 0.75f);

    assertEquals(0.75f, follower.update(0f, 0f, 0f).getLeft(), 1e-4f);
  }

  @Test
  public void driveAZigZag() {
    assertDrawn(stroke(500, 900, 700, 800, 500, 700, 700, 600, 500, 500));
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
  public void carSteering_neverTurnsOnTheSpot() {
    PathFollower follower = followerFor(new PathPoint(0.2f, -1f));
    follower.setCarSteering(true);

    Control control = follower.update(0f, 0f, 0f);

    assertTrue(control.getLeft() > control.getRight());
    assertTrue(control.getRight() > 0f);
  }

  /** Slow wheels are dragged along by the others, and the wheels slip in turns. */
  @Test
  public void fourWheelRobots_stayOnTheLine() {
    // Power the motors need, slip and track width: like TT motors, 520 motors and a big robot.
    float[][] robots = {{0.3f, 1.5f, 0.15f}, {0.48f, 1.5f, 0.15f}, {0.3f, 1.8f, 0.35f}};
    float[] tolerances = {0.10f, 0.10f, 0.20f};
    for (int i = 0; i < robots.length; i++) {
      for (List<PathPoint> stroke : Arrays.asList(square(), triangle(), circle())) {
        for (float speed : SPEEDS) {
          SimulatedRobot robot = new SimulatedRobot(robots[i][0], robots[i][1], robots[i][2]);
          assertDrawn(stroke, speed, robot, tolerances[i]);
        }
      }
    }
  }

  /** Turning on the spot or steering back and forth makes a circle look like a hexagon. */
  @Test
  public void circle_isDrivenSmoothly() {
    for (float speed : SPEEDS) {
      // Slow wheels are hardly dragged along, so the robot turns easily.
      SimulatedRobot robot = new SimulatedRobot(0.15f, 1.5f, 0.15f);
      robot.drag = 0.15;
      robot.maxPower = Math.max(robot.maxPower, speed);
      List<PathPoint> stroke = DrawingShape.CIRCLE.stroke;
      PathFollower follower = new PathFollower(PathPlanner.plan(stroke, 2f), speed);
      robot.start(PathPlanner.startHeading(stroke, 2f));

      int turnsOnTheSpot = 0;
      int leftTurns = 0;
      int updates = 0;
      while (follower.getStatus() == PathFollower.Status.FOLLOWING && updates < 3000) {
        double[] seen = robot.seenPose();
        Control control = follower.update((float) seen[0], (float) seen[1], (float) seen[2]);
        robot.apply(control);
        if (control.getLeft() * control.getRight() < 0f) turnsOnTheSpot++;
        if (control.getLeft() < control.getRight()) leftTurns++;
        updates++;
      }

      assertEquals(PathFollower.Status.FINISHED, follower.getStatus());
      String counts = turnsOnTheSpot + " and " + leftTurns + " of " + updates;
      assertEquals("should not turn on the spot, but " + counts, 0, turnsOnTheSpot);
      // The circle goes to the right.
      assertTrue("should hardly steer left, but " + counts, leftTurns < 0.15f * updates);
    }
  }

  @Test
  public void robotThatHardlyStartsTurning_finishesCorners() {
    for (List<PathPoint> stroke : Arrays.asList(square(), triangle(), circle())) {
      for (float speed : SPEEDS) {
        SimulatedRobot robot = new SimulatedRobot(0f, 1f, 0.15f);
        robot.hasFriction = true;
        assertDrawn(stroke, speed, robot, 0.20f);
      }
    }
  }

  @Test
  public void trackingJump_doesNotFinish() {
    PathFollower follower = followerFor(new PathPoint(0f, 3f));
    follower.update(0f, 0f, 0f);

    follower.update(0f, 1.5f, 0f);

    assertEquals(PathFollower.Status.FOLLOWING, follower.getStatus());
  }

  @Test
  public void carSteering_followsCornersAndCircles() {
    for (List<PathPoint> stroke : Arrays.asList(square(), circle())) {
      for (float speed : SPEEDS) {
        SimulatedRobot robot = new SimulatedRobot(0.15f, 1f, 0.2f);
        robot.carSteering = true;
        assertDrawn(stroke, speed, robot, 0.20f);
      }
    }
  }

  private static Control updateInPlace(PathFollower follower, int updates) {
    Control control = null;
    for (int update = 0; update < updates; update++) {
      control = follower.update(0f, 0f, 0f);
    }
    return control;
  }

  /** 1 m wide shapes. */
  private static List<PathPoint> square() {
    return stroke(0, 0, 0, -500, 500, -500, 500, 0, 0, 0);
  }

  private static List<PathPoint> triangle() {
    return stroke(0, 0, 500, 0, 250, -500, 0, 0);
  }

  private static List<PathPoint> circle() {
    List<PathPoint> circle = new ArrayList<>();
    for (int degrees = 0; degrees <= 360; degrees += 3) {
      double angle = Math.toRadians(degrees);
      circle.add(
          new PathPoint((float) (-300 * Math.cos(angle)), (float) (-300 * Math.sin(angle))));
    }
    return circle;
  }

  /** Plans the stroke, drives it and checks the result. */
  private static void assertDrawn(
      List<PathPoint> stroke, float maxSpeed, SimulatedRobot robot, float tolerance) {
    List<PathPoint> waypoints = PathPlanner.plan(stroke, METERS_PER_PIXEL);
    PathFollower follower = new PathFollower(waypoints, maxSpeed);
    follower.setCarSteering(robot.carSteering);
    robot.maxPower = Math.max(robot.maxPower, maxSpeed);
    robot.start(PathPlanner.startHeading(stroke, METERS_PER_PIXEL));

    float worstDeviation = 0f;
    for (int i = 0; i < 3000 && follower.getStatus() == PathFollower.Status.FOLLOWING; i++) {
      double[] seen = robot.seenPose();
      robot.apply(follower.update((float) seen[0], (float) seen[1], (float) seen[2]));
      worstDeviation =
          Math.max(worstDeviation, distanceToPath((float) robot.x, (float) robot.y, waypoints));
    }

    assertEquals("should finish", PathFollower.Status.FINISHED, follower.getStatus());
    PathPoint end = waypoints.get(waypoints.size() - 1);
    assertTrue(
        "should end near the last point",
        new PathPoint((float) robot.x, (float) robot.y).distanceTo(end) < 0.12f);
    assertTrue("should stay near the line, but was " + worstDeviation, worstDeviation < tolerance);
  }

  private static void assertDrawn(List<PathPoint> stroke) {
    assertDrawn(stroke, MAX_SPEED);
  }

  private static void assertDrawn(List<PathPoint> stroke, float maxSpeed) {
    assertDrawn(stroke, maxSpeed, new SimulatedRobot(0.3f, 1.5f, 0.15f), 0.10f);
  }

  private static float distanceToPath(float x, float y, List<PathPoint> waypoints) {
    PathPoint robot = new PathPoint(x, y);
    PathPoint previous = new PathPoint(0f, 0f);
    float closest = Float.MAX_VALUE;
    for (PathPoint waypoint : waypoints) {
      closest = Math.min(closest, PathPlanner.distanceToSegment(robot, previous, waypoint));
      previous = waypoint;
    }
    return closest;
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

  /** A robot with motor lag, a camera delay, dragged wheels and slip, at 30 Hz. */
  private static final class SimulatedRobot {
    private static final double STEP_S = 1 / 30.0;
    private static final double MOTOR_LAG_S = 0.12;
    private static final int CAMERA_DELAY_UPDATES = 4;
    private static final double TOP_SPEED_MPS = 0.8;
    private static final double WHEELBASE_M = 0.3;

    // How fast a slow wheel is dragged along by the others.
    double drag = 0.85;
    // What the speed mode lets through.
    double maxPower = 0.75;
    private final double minPower;
    private final double slip;
    private final double track;
    private final Deque<double[]> poses = new ArrayDeque<>();
    boolean carSteering = false;
    // Needs much more power to start turning than to keep turning, and rolls on.
    boolean hasFriction = false;
    double x;
    double y;
    double heading;
    private double left;
    private double right;
    private double rollingSpeed;
    private double rollingTurnRate;

    SimulatedRobot(double minPower, double slip, double track) {
      this.minPower = minPower;
      this.slip = slip;
      this.track = track;
    }

    void start(double heading) {
      this.heading = heading;
      for (int i = 0; i < CAMERA_DELAY_UPDATES; i++) poses.add(new double[] {x, y, heading});
    }

    double[] seenPose() {
      poses.add(new double[] {x, y, heading});
      return poses.remove();
    }

    void apply(Control control) {
      left += (turning(control.getLeft()) - left) * STEP_S / MOTOR_LAG_S;
      right += (turning(control.getRight()) - right) * STEP_S / MOTOR_LAG_S;
      double leftWheels = dragged(left, right, control.getLeft());
      double rightWheels = dragged(right, left, control.getRight());
      double speed = (leftWheels + rightWheels) / 2 * TOP_SPEED_MPS;
      double turnRate = (leftWheels - rightWheels) * TOP_SPEED_MPS / track / slip;
      if (carSteering) {
        // The firmware drives with the sum of both sides and steers with the difference.
        speed = turning((control.getLeft() + control.getRight()) / 2) * TOP_SPEED_MPS;
        double wheel = (control.getLeft() - control.getRight()) * Math.PI / 4;
        wheel = Math.max(-Math.PI / 6, Math.min(Math.PI / 6, wheel));
        turnRate = speed * Math.tan(wheel) / WHEELBASE_M;
      }
      if (hasFriction) {
        applyFriction(control);
        speed = rollingSpeed;
        turnRate = rollingTurnRate;
      }
      heading += turnRate * STEP_S;
      x += Math.sin(heading) * speed * STEP_S;
      y += Math.cos(heading) * speed * STEP_S;
    }

    private void applyFriction(Control control) {
      double leftPower = Math.max(-maxPower, Math.min(maxPower, control.getLeft()));
      double rightPower = Math.max(-maxPower, Math.min(maxPower, control.getRight()));
      double drive = (leftPower + rightPower) / 2;
      double turn = (leftPower - rightPower) / 2;
      boolean isTurning = Math.abs(rollingTurnRate) > 0.1;
      double driveStart = Math.abs(rollingSpeed) > 0.02 || isTurning ? 0.2 : 0.35;
      double turnStart = isTurning ? 0.35 : Math.abs(rollingSpeed) > 0.1 ? 0.4 : 0.7;
      double speed = Math.abs(drive) < driveStart ? 0 : 1.9 * (drive - Math.copySign(0.2, drive));
      double turnRate = Math.abs(turn) < turnStart ? 0 : 7.5 * (turn - Math.copySign(0.3, turn));
      rollingSpeed += (speed - rollingSpeed) * STEP_S / 0.25;
      rollingTurnRate += (turnRate - rollingTurnRate) * STEP_S / MOTOR_LAG_S;
    }

    private double turning(double power) {
      double turned = Math.max(0, (Math.abs(power) - minPower) / (1 - minPower));
      return power < 0 ? -turned : turned;
    }

    // Only a wheel driven backwards resists the others.
    private double dragged(double wheel, double other, float power) {
      return power < 0 ? wheel : Math.max(wheel, drag * other);
    }
  }
}
