package org.openbot.app.robot.drawing;

import static org.junit.Assert.assertEquals;

import com.google.ar.core.Pose;
import org.junit.Test;

public class StartFrameTest {

  /** Turns of the phone about the direction the camera looks: both landscapes and portraits. */
  private static final float[] ROLLS = {0f, 90f, 180f, -90f};

  private static final float[] TILTS = {0f, 15f, 30f, 45f, -20f};

  @Test
  public void movement_isTheSame_howeverThePhoneIsMounted() {
    for (float roll : ROLLS) {
      for (float tilt : TILTS) {
        StartFrame frame = new StartFrame(phoneAt(2f, -1f, 30f, tilt, roll), 0f);

        // Half a meter forward and a quarter to the right of a robot that looks 30 degrees right.
        double yaw = Math.toRadians(30);
        float x = (float) (2 + 0.5 * Math.sin(yaw) + 0.25 * Math.cos(yaw));
        float y = (float) (-1 + 0.5 * Math.cos(yaw) - 0.25 * Math.sin(yaw));
        PathPoint position = frame.positionOf(phoneAt(x, y, 75f, tilt, roll));

        String mount = "roll " + roll + ", tilt " + tilt;
        assertEquals(mount, 0.25f, position.x, 1e-3f);
        assertEquals(mount, 0.5f, position.y, 1e-3f);
      }
    }
  }

  @Test
  public void turning_isTheSame_howeverThePhoneIsMounted() {
    for (float roll : ROLLS) {
      for (float tilt : TILTS) {
        StartFrame frame = new StartFrame(phoneAt(0f, 0f, 30f, tilt, roll), 0f);
        for (float turned : new float[] {0f, 45f, 90f, 135f, -45f, -90f}) {
          float heading = frame.headingOf(phoneAt(0f, 0f, 30f + turned, tilt, roll));
          assertEquals("roll " + roll + ", tilt " + tilt, turned, Math.toDegrees(heading), 0.1);
        }
      }
    }
  }

  @Test
  public void robotStartsInTheDirectionOfTheLine() {
    for (float lineDegrees : new float[] {0f, 90f, 180f, -90f, 30f}) {
      double line = Math.toRadians(lineDegrees);
      StartFrame frame = new StartFrame(phoneAt(2f, -1f, 30f, 15f, 90f), (float) line);

      // Half a meter straight ahead.
      double yaw = Math.toRadians(30);
      float x = (float) (2 + 0.5 * Math.sin(yaw));
      float y = (float) (-1 + 0.5 * Math.cos(yaw));
      Pose pose = phoneAt(x, y, 30f, 15f, 90f);

      PathPoint position = frame.positionOf(pose);
      String message = "line " + lineDegrees;
      assertEquals(message, 0.5 * Math.sin(line), position.x, 1e-3);
      assertEquals(message, 0.5 * Math.cos(line), position.y, 1e-3);
      double error = frame.headingOf(pose) - line;
      assertEquals(message, 1.0, Math.cos(error), 1e-4);
    }
  }

  /** ARCore's camera pose: -z is where the camera looks, and x and y turn with the phone. */
  private static Pose phoneAt(float right, float forward, float yaw, float tilt, float roll) {
    return Pose.makeTranslation(right, 0.2f, -forward)
        .compose(rotation(0f, 1f, 0f, -yaw))
        .compose(rotation(1f, 0f, 0f, -tilt))
        .compose(rotation(0f, 0f, 1f, roll));
  }

  private static Pose rotation(float x, float y, float z, float degrees) {
    double half = Math.toRadians(degrees) / 2;
    float sin = (float) Math.sin(half);
    return Pose.makeRotation(x * sin, y * sin, z * sin, (float) Math.cos(half));
  }
}
