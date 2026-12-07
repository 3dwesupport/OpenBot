package org.openbot.app.robot.lineFollower;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

public class HsvCalibratorTest {

  private static HsvStats stats(double h, double s, double v) {
    return new HsvStats(h, s, v, 2, 5, 5, 100);
  }

  @Test
  public void blackTapeOnWhiteFloor_acceptsDarkRejectsFloor() {
    HsvCalibrator.Result r = HsvCalibrator.calibrate(stats(0, 20, 30), stats(0, 15, 220), 50);
    assertTrue(r.isUsable());
    assertTrue(r.darkLine);
    assertTrue(r.range.contains(90, 30, 35));
    assertFalse(r.range.contains(90, 30, 210));
  }

  @Test
  public void whiteTapeOnDarkFloor_isLightLine() {
    HsvCalibrator.Result r = HsvCalibrator.calibrate(stats(0, 10, 230), stats(0, 30, 60), 50);
    assertTrue(r.isUsable());
    assertFalse(r.darkLine);
    assertTrue(r.range.contains(0, 10, 225));
    assertFalse(r.range.contains(0, 30, 60));
  }

  @Test
  public void redTape_wrapsHueAndRejectsGreyFloor() {
    HsvCalibrator.Result r = HsvCalibrator.calibrate(stats(2, 200, 180), stats(20, 20, 200), 50);
    assertTrue(r.isUsable());
    assertTrue(r.range.wrapsHue());
    assertTrue(r.range.contains(178, 190, 170));
    assertTrue(r.range.contains(4, 190, 170));
    assertFalse(r.range.contains(4, 20, 200));
  }

  @Test
  public void sameLineAndFloor_isNotUsable() {
    HsvCalibrator.Result r = HsvCalibrator.calibrate(stats(0, 20, 120), stats(0, 22, 130), 50);
    assertFalse(r.isUsable());
  }

  @Test
  public void higherSensitivity_acceptsMore() {
    HsvStats line = stats(0, 20, 30);
    HsvStats floor = stats(0, 15, 220);
    int low = HsvCalibrator.calibrate(line, floor, 0).range.vMax;
    int high = HsvCalibrator.calibrate(line, floor, 100).range.vMax;
    assertTrue(high > low);
    double lowOffset = HsvCalibrator.calibrate(line, floor, 0).contrastOffset;
    double highOffset = HsvCalibrator.calibrate(line, floor, 100).contrastOffset;
    assertTrue(highOffset < lowOffset);
  }

  @Test
  public void defaultContrastOffset_dropsWithSensitivity() {
    assertEquals(25, HsvCalibrator.defaultContrastOffset(0), 1e-9);
    assertEquals(5, HsvCalibrator.defaultContrastOffset(100), 1e-9);
  }

  @Test
  public void hueDistance_wrapsAround() {
    assertEquals(4, HsvCalibrator.hueDistance(178, 2), 1e-9);
    assertEquals(10, HsvCalibrator.hueDistance(60, 70), 1e-9);
  }
}
