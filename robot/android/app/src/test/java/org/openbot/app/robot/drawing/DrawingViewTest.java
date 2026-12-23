package org.openbot.app.robot.drawing;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;

import org.junit.Test;

public class DrawingViewTest {

  @Test
  public void gridSquaresAreHalfAMeter() {
    assertArrayEquals(new float[] {0.5f}, DrawingView.getGridLines(1f), 1e-4f);
    assertArrayEquals(new float[] {0.25f, 0.5f, 0.75f}, DrawingView.getGridLines(2f), 1e-4f);
    for (int size = 1; size <= 5; size++) {
      assertEquals(2 * size - 1, DrawingView.getGridLines(size).length);
    }
  }
}
