package org.openbot.app.robot.lineFollower;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotSame;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

public class LineFollowerSettingsTest {

  @Test
  public void defaults_areBlackColourNotCalibrated() {
    LineFollowerSettings s = new LineFollowerSettings();
    assertEquals(DetectionMode.COLOR, s.mode);
    assertEquals(ColorPreset.BLACK.getRange(), s.activeRange());
    assertFalse(s.isCalibrated());
    assertTrue(s.isDarkLine());
  }

  @Test
  public void applyCalibration_switchesToCustomRange() {
    LineFollowerSettings s = new LineFollowerSettings();
    s.lineSample = new HsvStats(0, 20, 30, 2, 5, 5, 100);
    s.floorSample = new HsvStats(0, 15, 220, 2, 5, 5, 100);
    s.applyCalibration();
    assertEquals(ColorPreset.CUSTOM, s.preset);
    assertEquals(s.customRange, s.activeRange());
    assertTrue(s.isDarkLine());
  }

  @Test
  public void copy_isIndependent() {
    LineFollowerSettings s = new LineFollowerSettings();
    LineFollowerSettings c = s.copy();
    assertNotSame(s, c);
    c.sensitivity = 90;
    assertEquals(LineFollowerSettings.DEFAULT_SENSITIVITY, s.sensitivity);
  }

  @Test
  public void clampTilt_picksNearestOption() {
    assertEquals(0, LineFollowerSettings.clampTilt(-10));
    assertEquals(15, LineFollowerSettings.clampTilt(20));
    assertEquals(30, LineFollowerSettings.clampTilt(90));
  }

  @Test
  public void rangeCsv_roundTrip() {
    HsvRange r = new HsvRange(170, 10, 100, 255, 70, 255);
    assertEquals(r, HsvRange.fromCsv(r.toCsv()));
    assertNull(HsvRange.fromCsv("1,2"));
    assertNull(HsvRange.fromCsv(null));
  }
}
