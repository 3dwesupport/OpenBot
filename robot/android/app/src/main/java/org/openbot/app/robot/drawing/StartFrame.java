package org.openbot.app.robot.drawing;

import com.google.ar.core.Pose;

/**
 * Turns ARCore poses into positions on the drawing. The robot starts in the direction the line
 * starts in. It only uses the direction the camera looks, so it doesn't matter how the phone is
 * mounted: portrait, landscape, upside down or tilted.
 */
final class StartFrame {

  private static final float MIN_LENGTH = 1e-4f;

  private final Pose start;
  // Up on the drawing, as a unit vector on the floor, in the x and z of ARCore's world.
  private final float forwardX;
  private final float forwardZ;

  /** @param startHeading where the robot faces on the drawing, in radians to the right of up */
  StartFrame(Pose start, float startHeading) {
    this.start = start;
    float[] forward = floorForward(start);
    float cos = (float) Math.cos(startHeading);
    float sin = (float) Math.sin(startHeading);
    forwardX = cos * forward[0] + sin * forward[1];
    forwardZ = cos * forward[1] - sin * forward[0];
  }

  /** Meters to the right (x) and up (y) from the start of the line. */
  PathPoint positionOf(Pose pose) {
    float dx = pose.tx() - start.tx();
    float dz = pose.tz() - start.tz();
    return new PathPoint(toRight(dx, dz), toForward(dx, dz));
  }

  /** Radians to the right of up on the drawing. */
  float headingOf(Pose pose) {
    float[] forward = floorForward(pose);
    return (float) Math.atan2(toRight(forward[0], forward[1]), toForward(forward[0], forward[1]));
  }

  private float toRight(float x, float z) {
    return z * forwardX - x * forwardZ;
  }

  private float toForward(float x, float z) {
    return x * forwardX + z * forwardZ;
  }

  private static float[] floorForward(Pose pose) {
    float[] forward = pose.rotateVector(new float[] {0f, 0f, -1f});
    float length = (float) Math.hypot(forward[0], forward[2]);
    // The camera looks straight up or down, so there is no direction on the floor.
    if (length < MIN_LENGTH) return new float[] {0f, -1f};
    return new float[] {forward[0] / length, forward[2] / length};
  }
}
