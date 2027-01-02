package org.openbot.app.robot.drawing;

import static org.junit.Assert.assertEquals;

import org.junit.Test;

public class CompassViewTest {

  // Surface.ROTATION_0 to ROTATION_270.
  private static final int[] SCREEN_ROTATIONS = {0, 1, 2, 3};

  @Test
  public void heading_isTheSame_flatTiltedAndUpright() {
    for (int screenRotation : SCREEN_ROTATIONS) {
      for (int heading = 0; heading < 360; heading += 45) {
        for (int tilt = 0; tilt <= 90; tilt += 30) {
          float[] matrix = phone(heading, tilt, screenRotation);
          float measured = CompassView.headingOf(matrix, screenRotation);
          assertEquals(0, Math.IEEEremainder(measured - heading, 360), 0.01);
        }
      }
    }
  }

  // Rotation matrix of a phone tilted up from lying flat, in degrees.
  private static float[] phone(int heading, int tilt, int screenRotation) {
    double h = Math.toRadians(heading);
    double t = Math.toRadians(tilt);
    double[] right = {Math.cos(h), -Math.sin(h), 0};
    double[] top = {Math.cos(t) * Math.sin(h), Math.cos(t) * Math.cos(h), Math.sin(t)};
    double[] out = {-Math.sin(t) * Math.sin(h), -Math.sin(t) * Math.cos(h), Math.cos(t)};
    double angle = Math.toRadians(90 * screenRotation);
    float[] matrix = new float[9];
    for (int i = 0; i < 3; i++) {
      matrix[3 * i] = (float) (Math.cos(angle) * right[i] + Math.sin(angle) * top[i]);
      matrix[3 * i + 1] = (float) (Math.cos(angle) * top[i] - Math.sin(angle) * right[i]);
      matrix[3 * i + 2] = (float) out[i];
    }
    return matrix;
  }
}
