package org.openbot.app.robot.lineFollower;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import org.junit.Before;
import org.junit.Test;
import org.openbot.app.robot.vehicle.Control;

public class LineSteeringTest {
  private LineSteering steering;
  private LineFollowerSettings s;

  @Before
  public void setUp() {
    s = new LineFollowerSettings();
    steering = new LineSteering();
    steering.apply(s);
  }

  private static LineTrackingResult line(double positionPct, double angleDeg) {
    return line(positionPct, angleDeg, 0);
  }

  private static LineTrackingResult line(double positionPct, double angleDeg, double curveDeg) {
    return new LineTrackingResult(
        true,
        new boolean[] {true, true, true},
        new float[3],
        new float[3],
        positionPct,
        angleDeg,
        curveDeg,
        1,
        0);
  }

  @Test
  public void centredLine_drivesStraightAtBaseSpeed() {
    Control c = steering.compute(line(0, 0), 1, 0);
    assertEquals(0.5f, c.getLeft(), 1e-6);
    assertEquals(0.5f, c.getRight(), 1e-6);
  }

  @Test
  public void lineOnTheRight_turnsRight() {
    Control c = steering.compute(line(50, 0), 1, 0);
    assertTrue(c.getLeft() > c.getRight());
    // 0.3 * 0.5 = 0.15 turn.
    assertEquals(0.65f, c.getLeft(), 1e-6);
    assertEquals(0.35f, c.getRight(), 1e-6);
  }

  @Test
  public void angleTerm_weighsMoreThanPosition() {
    double fromAngle = LineSteering.combinedError(line(0, 30), s.kAngle, s.kPos);
    double fromPosition = LineSteering.combinedError(line(30, 0), s.kAngle, s.kPos);
    assertTrue(fromAngle > fromPosition);
  }

  @Test
  public void lineToTheLeft_turnsLeft() {
    Control c = steering.compute(line(-20, -20), 1, 0);
    assertTrue(c.getRight() > c.getLeft());
  }

  @Test
  public void bigAngle_slowsDown() {
    Control straight = steering.compute(line(0, 0), 1, 0);
    steering.reset();
    Control curve = steering.compute(line(0, 60), 1, 0);
    double straightAvg = (straight.getLeft() + straight.getRight()) / 2.0;
    double curveAvg = (curve.getLeft() + curve.getRight()) / 2.0;
    assertTrue(curveAvg < straightAvg);
  }

  @Test
  public void bendAhead_slowsDownBeforeTheAngleGrows() {
    Control straight = steering.compute(line(0, 0), 1, 0);
    steering.reset();
    Control bendAhead = steering.compute(line(0, 0, 60), 1, 0);
    // Full bend: 0.5 * (1 - 0.7) = 0.15.
    assertEquals(0.5f, straight.getLeft(), 1e-6);
    assertEquals(0.15f, bendAhead.getLeft(), 1e-6);
  }

  @Test
  public void smallBend_doesNotSlowDown() {
    Control c = steering.compute(line(0, 0, LineSteering.CURVE_START_DEG), 1, 0);
    assertEquals(0.5f, c.getLeft(), 1e-6);
  }

  @Test
  public void turn_isLimitedByMaxCorrection() {
    s.maxCorrection = 0.2;
    Control c = steering.compute(line(100, 90), 1, 0);
    // Base 0.5 * 0.3 at full bend, halved at full turn = 0.075; turn capped at 0.2.
    assertEquals(0.275f, c.getLeft(), 1e-6);
    assertEquals(-0.125f, c.getRight(), 1e-6);
  }

  @Test
  public void fullTurn_letsInnerWheelReverse() {
    s.maxCorrection = 1;
    s.minSpeed = 0;
    Control c = steering.compute(line(100, 90), 1, 0);
    assertEquals(-LineSteering.PIVOT_REVERSE, c.getRight(), 1e-6);
    assertTrue(c.getLeft() > 0.9f);
  }

  @Test
  public void search_creepsStraight() {
    Control c = steering.search(0.5);
    assertEquals(LineSteering.SEARCH_SPEED * 0.5, c.getLeft(), 1e-6);
    assertEquals(c.getLeft(), c.getRight(), 1e-6);
  }

  @Test
  public void pivot_spinsOnItsAxis() {
    Control right = steering.pivot(1, 1);
    assertEquals(1f, right.getLeft(), 1e-6);
    assertEquals(-LineSteering.SPIN_REVERSE_SHARE, right.getRight(), 1e-6);
    s.maxSpeed = 0.8;
    Control left = steering.pivot(-1, 0.5);
    assertEquals(-0.4 * LineSteering.SPIN_REVERSE_SHARE, left.getLeft(), 1e-6);
    assertEquals(0.4f, left.getRight(), 1e-6);
  }

  @Test
  public void lastError_isKeptAfterResetAndClearedOnRequest() {
    assertTrue(Double.isNaN(steering.lastError()));
    steering.compute(line(50, 0), 1, 0);
    steering.reset();
    assertEquals(0.15, steering.lastError(), 1e-9);
    steering.clearLastError();
    assertTrue(Double.isNaN(steering.lastError()));
  }

  @Test
  public void speedScale_lowersBaseSpeed() {
    Control c = steering.compute(line(0, 0), 0.4, 0);
    assertEquals(0.2f, c.getLeft(), 1e-6);
  }

  @Test
  public void mix_keepsTheTurnAtTopSpeed() {
    Control c = LineSteering.mix(0.9, 0.3, -1, 1);
    assertEquals(1.0f, c.getLeft(), 1e-6);
    assertEquals(0.4f, c.getRight(), 1e-6);
  }

  @Test
  public void mix_respectsMinSpeed() {
    Control c = LineSteering.mix(0.1, 0.6, -0.2, 1);
    assertEquals(0.7f, c.getLeft(), 1e-6);
    assertEquals(-0.2f, c.getRight(), 1e-6);
  }

  @Test
  public void pidMode_usesPidGains() {
    s.steeringMode = LineSteering.Mode.PID;
    s.kp = 2;
    s.maxCorrection = 1;
    Control c = steering.compute(line(10, 0), 1, 0);
    // error 0.03, kp 2 = 0.06 turn.
    assertEquals(0.56f, c.getLeft(), 1e-6);
  }

  @Test
  public void steeringGain_scalesTheTurn() {
    s.steeringGain = 2;
    Control c = steering.compute(line(50, 0), 1, 0);
    assertEquals(0.8f, c.getLeft(), 1e-6);
  }

  @Test
  public void steeringCsv_roundTripAndClamp() {
    s.steeringMode = LineSteering.Mode.PID;
    s.kp = 1.5;
    s.maxFps = 99;
    LineFollowerSettings back = new LineFollowerSettings();
    back.steeringFromCsv(s.steeringToCsv());
    assertEquals(LineSteering.Mode.PID, back.steeringMode);
    assertEquals(1.5, back.kp, 1e-9);
    assertEquals(30, back.maxFps);
    back.steeringFromCsv("broken");
    assertEquals(1.5, back.kp, 1e-9);
  }
}
