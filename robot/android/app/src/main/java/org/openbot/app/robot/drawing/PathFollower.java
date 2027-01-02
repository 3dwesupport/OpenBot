package org.openbot.app.robot.drawing;

import java.util.List;
import org.openbot.app.robot.vehicle.Control;

/**
 * Steers the robot through a list of waypoints, one after the other.
 *
 * <p>Positions are in meters from the start of the line, as on the drawing: x to the right, y up.
 * Heading is in radians, 0 along y and growing towards x.
 */
public final class PathFollower {

  public enum Status {
    FOLLOWING,
    FINISHED,
    OFF_COURSE,
    STUCK
  }

  // Control values are fractions of the full motor command (255), whatever the speed mode.
  // Below this the motors only hum.
  private static final float MIN_SPEED = 0.4f;
  // The slow and normal speeds give no more than this.
  private static final float MAX_COMMAND = 0.75f;
  // Full steering of a robot that steers like a car.
  private static final float CAR_STEERING = 0.35f;

  // Beyond this the robot rotates on the spot instead of driving a curve.
  private static final float TURN_IN_PLACE_ANGLE_RAD = 0.7f;
  // In a curve it keeps driving for longer, as every turn on the spot leaves a corner.
  private static final float CURVE_TURN_IN_PLACE_ANGLE_RAD = 1.2f;
  // A turn on the spot goes on until the robot faces the line this well.
  private static final float TURN_DONE_ANGLE_RAD = 0.25f;
  // The robot rolls on and the camera is late, so steer from where it will be in this many updates.
  private static final int LOOK_AHEAD_UPDATES = 4;
  // The robot aims this far along the line, so its direction changes smoothly in a curve.
  private static final float AIM_DISTANCE_M = 0.23f;
  // Gentler than after a corner, so the robot doesn't swing from side to side.
  private static final float CURVE_STEERING = 0.6f;
  // Robots need different steering for the same curve, so add what is missing bit by bit.
  private static final float TRIM_GAIN = 0.01f;
  private static final float MAX_TRIM = 0.3f;
  // Anything more in one update is not a movement to steer by.
  private static final float MAX_MOVE_M = 0.1f;
  private static final float WAYPOINT_RADIUS_M = 0.08f;
  // A car needs room to turn, so it goes for the next waypoint this early.
  private static final float CAR_WAYPOINT_RADIUS_M = 0.5f;
  // Corners and the end are approached slowly, so the robot doesn't cut or overshoot them.
  private static final float CORNER_ANGLE_RAD = 0.6f;
  private static final float CORNER_RADIUS_M = 0.05f;
  private static final float SLOW_DOWN_DISTANCE_M = 0.30f;
  // This far from the line, or this much further from a waypoint than the closest approach, means
  // the robot is lost.
  private static final float OFF_COURSE_M = 0.30f;

  // Turning in place and starting off need more torque than driving, and how much more depends on
  // the floor and the battery. If the robot hasn't moved over a window of updates, push harder.
  private static final int STALL_WINDOW_UPDATES = 5;
  // The robot needs a moment to react to a new kind of movement.
  private static final int REACTION_UPDATES = 10;
  private static final float STALL_MIN_MOVE_M = 0.005f;
  private static final float STALL_MIN_TURN_RAD = 0.025f;
  private static final float BOOST_STEP = 0.07f;
  private static final float MAX_BOOST = 0.4f;

  // At 30 updates per second: 3 s without any movement, or 10 s without getting closer.
  private static final int STUCK_UPDATES = 90;
  private static final int NO_PROGRESS_UPDATES = 300;
  private static final float MIN_PROGRESS_M = 0.01f;

  private static final Control STOP = new Control(0f, 0f);

  private final List<PathPoint> waypoints;
  private final float maxSpeed;
  private final boolean[] slowApproach;
  // Unit vector along the segment that ends at each waypoint.
  private final PathPoint[] segmentDirections;
  private int targetIndex = 0;
  private float closestDistance = Float.MAX_VALUE;
  private Status status = Status.FOLLOWING;

  private float windowX, windowY, windowHeading;
  private int windowUpdates = -REACTION_UPDATES;
  private int stalledUpdates = 0;
  private boolean isTurning = false;
  private boolean carSteering = false;
  // Extra steering in a curve, positive to the right.
  private float trim = 0f;
  // Kept apart, so a hard turn doesn't make the robot drive faster than the user chose.
  private float turnBoost = 0f;
  private float driveBoost = 0f;

  // Movement per update, smoothed.
  private boolean hasLastPose = false;
  private float lastX, lastY, lastHeading;
  private float speedX, speedY, turnRate;

  private float progressDistance = Float.MAX_VALUE;
  private int updatesWithoutProgress = 0;

  /**
   * @param waypoints in meters from the robot's start, as returned by {@link PathPlanner}
   * @param maxSpeed as a fraction of the full motor command
   */
  public PathFollower(List<PathPoint> waypoints, float maxSpeed) {
    if (waypoints.isEmpty()) throw new IllegalArgumentException("No waypoints to follow");
    this.waypoints = waypoints;
    this.maxSpeed = maxSpeed;
    this.slowApproach = findSlowApproachPoints(waypoints);
    this.segmentDirections = findSegmentDirections(waypoints);
  }

  /** A robot that steers like a car (RC truck) cannot turn on the spot. */
  public void setCarSteering(boolean carSteering) {
    this.carSteering = carSteering;
  }

  public Status getStatus() {
    return status;
  }

  /** Call after the robot was paused, so the pause doesn't count as being stuck. */
  public void resume() {
    restartStallCheck();
    stalledUpdates = 0;
    hasLastPose = false;
  }

  /** The control to apply now; stops once the path is finished, or the robot is lost or stuck. */
  public Control update(float x, float y, float heading) {
    if (status != Status.FOLLOWING) return STOP;

    PathPoint robot = new PathPoint(x, y);
    trackMotion(x, y, heading);
    PathPoint ahead =
        new PathPoint(x + LOOK_AHEAD_UPDATES * speedX, y + LOOK_AHEAD_UPDATES * speedY);
    while (hasReachedTarget(ahead)) {
      if (++targetIndex == waypoints.size()) {
        status = Status.FINISHED;
        return STOP;
      }
      closestDistance = Float.MAX_VALUE;
      progressDistance = Float.MAX_VALUE;
    }

    PathPoint target = waypoints.get(targetIndex);
    float distance = robot.distanceTo(target);
    closestDistance = Math.min(closestDistance, distance);
    if (distance > closestDistance + OFF_COURSE_M || distanceToLine(robot) > OFF_COURSE_M) {
      status = Status.OFF_COURSE;
      return STOP;
    }

    PathPoint aim = carSteering ? target : aimAlongLine(ahead);
    float bearing = (float) Math.atan2(aim.x - ahead.x, aim.y - ahead.y);
    float headingError = normalizeAngle(bearing - heading - LOOK_AHEAD_UPDATES * turnRate);
    boolean wasTurning = isTurning;
    // A robot that stalls in a curve also turns on the spot, which has the most turning power.
    boolean keepTurning = isTurning || stalledUpdates > 0;
    float startAngle = isInCurve() ? CURVE_TURN_IN_PLACE_ANGLE_RAD : TURN_IN_PLACE_ANGLE_RAD;
    float turnAngle = keepTurning ? TURN_DONE_ANGLE_RAD : startAngle;
    isTurning = !carSteering && Math.abs(headingError) > turnAngle;
    if (isTurning != wasTurning) restartStallCheck();
    trackStall(x, y, heading);
    trackProgress(distance);
    if (stalledUpdates >= STUCK_UPDATES || updatesWithoutProgress >= NO_PROGRESS_UPDATES) {
      status = Status.STUCK;
      return STOP;
    }
    return steer(headingError, ahead.distanceTo(target));
  }

  /** The point to steer to: a bit further along the line, but never past a corner. */
  private PathPoint aimAlongLine(PathPoint robot) {
    PathPoint from = targetIndex == 0 ? new PathPoint(0f, 0f) : waypoints.get(targetIndex - 1);
    PathPoint direction = segmentDirections[targetIndex];
    float along = (robot.x - from.x) * direction.x + (robot.y - from.y) * direction.y;
    along = Math.max(0f, along);
    from = new PathPoint(from.x + along * direction.x, from.y + along * direction.y);
    float remaining = AIM_DISTANCE_M;
    // The last waypoint is always approached slowly, so this ends there.
    for (int i = targetIndex; ; i++) {
      PathPoint to = waypoints.get(i);
      float length = from.distanceTo(to);
      if (length >= remaining) {
        float t = remaining / length;
        return new PathPoint(from.x + t * (to.x - from.x), from.y + t * (to.y - from.y));
      }
      if (slowApproach[i]) return to;
      remaining -= length;
      from = to;
    }
  }

  /** Not right after the start or a corner, where the robot may have to turn on the spot. */
  private boolean isInCurve() {
    return targetIndex > 0 && !slowApproach[targetIndex - 1];
  }

  private void trackMotion(float x, float y, float heading) {
    if (hasLastPose && Math.hypot(x - lastX, y - lastY) < MAX_MOVE_M) {
      speedX += 0.5f * (x - lastX - speedX);
      speedY += 0.5f * (y - lastY - speedY);
      turnRate += 0.5f * (normalizeAngle(heading - lastHeading) - turnRate);
    } else {
      speedX = speedY = turnRate = 0f;
    }
    hasLastPose = true;
    lastX = x;
    lastY = y;
    lastHeading = heading;
  }

  /** Distance to the part of the line the robot is driving along now. */
  private float distanceToLine(PathPoint robot) {
    float closest = Float.MAX_VALUE;
    // A car heads for the next waypoint while still on an earlier part.
    for (int i = carSteering ? 0 : targetIndex; i <= targetIndex; i++) {
      PathPoint start = i == 0 ? new PathPoint(0f, 0f) : waypoints.get(i - 1);
      closest = Math.min(closest, PathPlanner.distanceToSegment(robot, start, waypoints.get(i)));
    }
    return closest;
  }

  /** Close enough, or already past the waypoint along the segment leading to it. */
  private boolean hasReachedTarget(PathPoint robot) {
    PathPoint target = waypoints.get(targetIndex);
    float radius = slowApproach[targetIndex] ? CORNER_RADIUS_M : WAYPOINT_RADIUS_M;
    if (carSteering && targetIndex < waypoints.size() - 1) radius = CAR_WAYPOINT_RADIUS_M;
    if (robot.distanceTo(target) < radius) return true;

    PathPoint direction = segmentDirections[targetIndex];
    return (target.x - robot.x) * direction.x + (target.y - robot.y) * direction.y < 0f;
  }

  private void restartStallCheck() {
    windowUpdates = -REACTION_UPDATES;
  }

  private void trackStall(float x, float y, float heading) {
    if (++windowUpdates <= 0) {
      startStallWindow(x, y, heading);
      return;
    }
    if (windowUpdates < STALL_WINDOW_UPDATES) return;

    float moved = (float) Math.hypot(x - windowX, y - windowY);
    float turned = Math.abs(normalizeAngle(heading - windowHeading));
    if (moved < STALL_MIN_MOVE_M && turned < STALL_MIN_TURN_RAD) {
      stalledUpdates += STALL_WINDOW_UPDATES;
      if (isTurning) {
        turnBoost = Math.min(MAX_BOOST, turnBoost + BOOST_STEP);
      } else {
        driveBoost = Math.min(MAX_BOOST, driveBoost + BOOST_STEP);
      }
    } else {
      stalledUpdates = 0;
    }
    startStallWindow(x, y, heading);
    windowUpdates = 0;
  }

  private void startStallWindow(float x, float y, float heading) {
    windowX = x;
    windowY = y;
    windowHeading = heading;
  }

  /** Moving is not enough: the robot could be spinning around or driving in circles. */
  private void trackProgress(float distance) {
    if (distance < progressDistance - MIN_PROGRESS_M) {
      progressDistance = distance;
      updatesWithoutProgress = 0;
    } else {
      updatesWithoutProgress++;
    }
  }

  private Control steer(float headingError, float distance) {
    // 0 is straight ahead, 1 is a full turn.
    float turn = Math.min(1f, Math.abs(headingError) / TURN_IN_PLACE_ANGLE_RAD);
    if (isTurning) {
      trim = 0f;
      float power = MIN_SPEED + (maxSpeed - MIN_SPEED) * turn + turnBoost;
      return turnTowards(headingError, power, -power);
    }

    float slowest = MIN_SPEED + driveBoost;
    float speed = maxSpeed;
    if (slowApproach[targetIndex]) {
      speed = Math.min(speed, maxSpeed * distance / SLOW_DOWN_DISTANCE_M);
    }
    speed = Math.max(speed, slowest);

    if (carSteering) {
      speed += (slowest - speed) * turn;
      // The difference between the sides steers and their average drives.
      float steering =
          Math.min(CAR_STEERING * turn, Math.max(0f, Math.max(MAX_COMMAND, maxSpeed) - speed));
      return turnTowards(headingError, speed + steering, speed - steering);
    }
    float strength = 1f;
    if (isInCurve()) {
      strength = CURVE_STEERING;
      // A faster robot turns more before the camera sees it, so steer less.
      turn /= Math.max(1f, maxSpeed / MAX_COMMAND);
      trim = clamp(trim + TRIM_GAIN * headingError, MAX_TRIM);
    } else {
      trim = 0f;
    }
    float steering = clamp(Math.copySign(turn, headingError) + trim, 1f);
    turn = Math.abs(steering);
    // Runs backwards in sharp turns; a slow wheel would only be dragged along by the others.
    return turnTowards(steering, speed, speed * (1f - strength * turn - turn * turn));
  }

  private static float clamp(float value, float limit) {
    return Math.max(-limit, Math.min(limit, value));
  }

  private static Control turnTowards(float headingError, float outer, float inner) {
    return headingError > 0f ? new Control(outer, inner) : new Control(inner, outer);
  }

  private static boolean[] findSlowApproachPoints(List<PathPoint> waypoints) {
    boolean[] slowApproach = new boolean[waypoints.size()];
    PathPoint previous = new PathPoint(0f, 0f);
    for (int i = 0; i < waypoints.size() - 1; i++) {
      PathPoint current = waypoints.get(i);
      PathPoint next = waypoints.get(i + 1);
      float incoming = (float) Math.atan2(current.x - previous.x, current.y - previous.y);
      float outgoing = (float) Math.atan2(next.x - current.x, next.y - current.y);
      slowApproach[i] = Math.abs(normalizeAngle(outgoing - incoming)) > CORNER_ANGLE_RAD;
      previous = current;
    }
    slowApproach[waypoints.size() - 1] = true;
    return slowApproach;
  }

  private static PathPoint[] findSegmentDirections(List<PathPoint> waypoints) {
    PathPoint[] directions = new PathPoint[waypoints.size()];
    PathPoint previous = new PathPoint(0f, 0f);
    for (int i = 0; i < waypoints.size(); i++) {
      PathPoint current = waypoints.get(i);
      float length = previous.distanceTo(current);
      directions[i] =
          length == 0f
              ? new PathPoint(0f, 0f)
              : new PathPoint((current.x - previous.x) / length, (current.y - previous.y) / length);
      previous = current;
    }
    return directions;
  }

  /** Maps an angle to (-pi, pi]. */
  private static float normalizeAngle(float angle) {
    double twoPi = 2 * Math.PI;
    double wrapped = angle - twoPi * Math.floor((angle + Math.PI) / twoPi);
    return (float) (wrapped == -Math.PI ? Math.PI : wrapped);
  }
}
