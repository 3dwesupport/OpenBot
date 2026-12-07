package org.openbot.app.robot.lineFollower;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

public class HsvRangeTest {

  @Test
  public void normalHue_doesNotWrap() {
    HsvRange range = new HsvRange(40, 85, 80, 255, 50, 255);
    assertFalse(range.wrapsHue());
    assertArrayEquals(new double[] {40, 80, 50}, range.lowerA(), 0);
    assertArrayEquals(new double[] {85, 255, 255}, range.upperA(), 0);
  }

  @Test
  public void redHue_wrapsIntoTwoRanges() {
    HsvRange range = new HsvRange(170, 10, 100, 255, 70, 255);
    assertTrue(range.wrapsHue());
    assertArrayEquals(new double[] {170, 100, 70}, range.lowerA(), 0);
    assertArrayEquals(new double[] {179, 255, 255}, range.upperA(), 0);
    assertArrayEquals(new double[] {0, 100, 70}, range.lowerB(), 0);
    assertArrayEquals(new double[] {10, 255, 255}, range.upperB(), 0);
  }

  @Test
  public void redHue_containsBothEnds() {
    HsvRange range = new HsvRange(170, 10, 100, 255, 70, 255);
    assertTrue(range.contains(175, 200, 200));
    assertTrue(range.contains(5, 200, 200));
    assertFalse(range.contains(90, 200, 200));
  }

  @Test
  public void contains_checksSaturationAndValue() {
    HsvRange range = new HsvRange(40, 85, 80, 255, 50, 255);
    assertTrue(range.contains(60, 100, 100));
    assertFalse(range.contains(60, 40, 100));
    assertFalse(range.contains(60, 100, 20));
  }

  @Test
  public void values_areClampedAndOrdered() {
    HsvRange range = new HsvRange(-5, 300, 255, 10, 400, -1);
    assertEquals(0, range.hMin);
    assertEquals(179, range.hMax);
    assertEquals(10, range.sMin);
    assertEquals(255, range.sMax);
    assertEquals(0, range.vMin);
    assertEquals(255, range.vMax);
  }

  @Test
  public void equalRanges_areEqual() {
    assertEquals(new HsvRange(1, 2, 3, 4, 5, 6), new HsvRange(1, 2, 3, 4, 5, 6));
    assertEquals(
        new HsvRange(1, 2, 3, 4, 5, 6).hashCode(), new HsvRange(1, 2, 3, 4, 5, 6).hashCode());
  }
}
