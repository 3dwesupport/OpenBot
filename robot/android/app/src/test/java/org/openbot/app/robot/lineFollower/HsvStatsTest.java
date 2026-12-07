package org.openbot.app.robot.lineFollower;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

public class HsvStatsTest {

  static byte[] pixels(int[][] hsv) {
    byte[] out = new byte[hsv.length * 3];
    for (int i = 0; i < hsv.length; i++) {
      for (int c = 0; c < 3; c++) out[3 * i + c] = (byte) hsv[i][c];
    }
    return out;
  }

  @Test
  public void noPixels_returnsNull() {
    assertNull(HsvStats.fromPixels(new byte[0], 0));
  }

  @Test
  public void meanAndStd_ofSaturationAndValue() {
    HsvStats stats = HsvStats.fromPixels(pixels(new int[][] {{60, 100, 200}, {60, 200, 240}}), 2);
    assertEquals(60, stats.meanH, 0.01);
    assertEquals(150, stats.meanS, 0.01);
    assertEquals(220, stats.meanV, 0.01);
    assertEquals(50, stats.stdS, 0.01);
    assertEquals(20, stats.stdV, 0.01);
    assertEquals(0, stats.stdH, 0.01);
  }

  @Test
  public void redHue_circularMeanStaysNearZero() {
    HsvStats stats = HsvStats.fromPixels(pixels(new int[][] {{178, 200, 200}, {2, 200, 200}}), 2);
    double distance = HsvCalibrator.hueDistance(stats.meanH, 0);
    assertTrue("mean " + stats.meanH, distance < 0.5);
    assertTrue(stats.stdH < 5);
  }

  @Test
  public void chromatic_dependsOnSaturation() {
    assertTrue(HsvStats.fromPixels(pixels(new int[][] {{0, 200, 200}}), 1).isChromatic());
    assertFalse(HsvStats.fromPixels(pixels(new int[][] {{0, 10, 200}}), 1).isChromatic());
  }

  @Test
  public void csv_roundTrip() {
    HsvStats stats = new HsvStats(10.5, 20, 30, 1.25, 2, 3, 99);
    HsvStats back = HsvStats.fromCsv(stats.toCsv());
    assertEquals(10.5, back.meanH, 0);
    assertEquals(1.25, back.stdH, 0);
    assertEquals(99, back.count);
    assertNull(HsvStats.fromCsv("1,2,3"));
    assertNull(HsvStats.fromCsv("a,b,c,d,e,f,g"));
    assertNull(HsvStats.fromCsv(null));
  }
}
