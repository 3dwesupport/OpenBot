package org.openbot.app.robot.lineFollower;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Before;
import org.junit.Test;
import org.openbot.app.robot.lineFollower.LineFollowerState.StopReason;
import org.openbot.app.robot.vehicle.Control;

public class LineFollowerControllerTest {
  private LineFollowerController controller;

  @Before
  public void setUp() {
    LineSteering steering = new LineSteering();
    steering.apply(new LineFollowerSettings());
    controller = new LineFollowerController(steering);
  }

  private static LineTrackingResult seen(long t) {
    return new LineTrackingResult(
        true, new boolean[] {true, true, true}, new float[3], new float[3], 0, 0, 0, 1, t);
  }

  private static LineTrackingResult seenRight(long t) {
    return new LineTrackingResult(
        true, new boolean[] {true, true, true}, new float[3], new float[3], 80, 60, 0, 1, t);
  }

  private static LineTrackingResult lost(long t) {
    return new LineTrackingResult(
        false, new boolean[3], new float[3], new float[3], 0, 0, Double.NaN, 0, t);
  }

  private void startRunning() {
    controller.onCameraReady();
    assertTrue(controller.start());
  }

  private static boolean isStop(Control c) {
    return c.getLeft() == 0 && c.getRight() == 0;
  }

  @Test
  public void cannotStartBeforeCamera() {
    assertFalse(controller.start());
    assertEquals(LineFollowerState.IDLE, controller.getState());
  }

  @Test
  public void cannotStartWhileCalibrating() {
    controller.onCameraReady();
    controller.setCalibrating(true);
    assertFalse(controller.start());
    controller.setCalibrating(false);
    assertTrue(controller.start());
  }

  @Test
  public void tracking_drivesForward() {
    startRunning();
    Control c = controller.onFrame(seen(0), 1, 0);
    assertTrue(c.getLeft() > 0 && c.getRight() > 0);
    assertEquals(LineFollowerState.TRACKING, controller.getState());
  }

  private static LineTrackingResult seenLeft(long t) {
    return new LineTrackingResult(
        true, new boolean[] {true, true, true}, new float[3], new float[3], -80, -60, 0, 1, t);
  }

  private static LineTrackingResult weak(long t) {
    return new LineTrackingResult(
        true, new boolean[] {false, false, true}, new float[3], new float[3], 80, 0, 0, 0.2, t);
  }

  // Turning right (left wheel faster), then the line is gone.
  private void pivotRight() {
    startRunning();
    Control last = controller.onFrame(seenRight(0), 1, 0);
    assertTrue(last.getLeft() > last.getRight());
    assertTrue(isStop(controller.onFrame(lost(50), 1, 50)));
    assertEquals(LineFollowerState.PIVOTING, controller.getState());
  }

  @Test
  public void lineLost_stopsThenSpinsRight() {
    pivotRight();
    assertTrue(isStop(controller.onFrame(lost(100), 1, 100)));
    long turnAt = 50 + LineFollowerController.PIVOT_STOP_MS;
    Control c = controller.onFrame(lost(turnAt), 1, turnAt);
    assertEquals(1f, c.getLeft(), 1e-6);
    assertEquals(-LineSteering.SPIN_REVERSE_SHARE, c.getRight(), 1e-6);
  }

  @Test
  public void lineLost_whileTurningLeft_spinsLeft() {
    startRunning();
    controller.onFrame(seenLeft(0), 1, 0);
    controller.onFrame(lost(50), 1, 50);
    long turnAt = 50 + LineFollowerController.PIVOT_STOP_MS;
    Control c = controller.onFrame(lost(turnAt), 1, turnAt);
    assertEquals(-LineSteering.SPIN_REVERSE_SHARE, c.getLeft(), 1e-6);
    assertEquals(1f, c.getRight(), 1e-6);
  }

  @Test
  public void lowMeanConfidence_alsoStartsTheTurn() {
    startRunning();
    controller.onFrame(seenRight(0), 1, 0);
    // Mean 0.6, 0.4, 0.3, 0.25: the turn starts once it is below 0.3.
    controller.onFrame(weak(50), 1, 50);
    controller.onFrame(weak(100), 1, 100);
    controller.onFrame(weak(150), 1, 150);
    assertEquals(LineFollowerState.TRACKING, controller.getState());
    controller.onFrame(weak(200), 1, 200);
    assertEquals(LineFollowerState.PIVOTING, controller.getState());
  }

  @Test
  public void pivot_endsWhenMeanConfidenceIsBack() {
    pivotRight();
    controller.onFrame(lost(100), 1, 100);
    // Mean 0.625: still below the exit level.
    controller.onFrame(seen(150), 1, 150);
    assertEquals(LineFollowerState.PIVOTING, controller.getState());
    Control c = controller.onFrame(seen(200), 1, 200);
    assertEquals(LineFollowerState.RECOVERING, controller.getState());
    assertTrue(c.getLeft() > 0 && c.getRight() > 0);
  }

  @Test
  public void pivot_endsLineAfterTimeout() {
    pivotRight();
    controller.onFrame(lost(1000), 1, 1000);
    assertEquals(LineFollowerState.PIVOTING, controller.getState());
    long end = 50 + LineFollowerController.PIVOT_TIMEOUT_MS;
    assertTrue(isStop(controller.onFrame(lost(end), 1, end)));
    assertEquals(StopReason.LINE_ENDED, controller.getStopReason());
  }

  @Test
  public void watchdog_endsLineWhilePivoting() {
    pivotRight();
    long now = 50 + LineFollowerController.PIVOT_TIMEOUT_MS;
    assertTrue(controller.check(now, now, true));
    assertEquals(StopReason.LINE_ENDED, controller.getStopReason());
  }

  @Test
  public void lineLostWhileGoingStraight_creepsInsteadOfTurning() {
    startRunning();
    controller.onFrame(seen(0), 1, 0);
    controller.onFrame(lost(50), 1, 50);
    controller.onFrame(lost(100), 1, 100);
    Control c = controller.onFrame(lost(150), 1, 150);
    assertEquals(LineFollowerState.LINE_LOST, controller.getState());
    assertEquals(c.getLeft(), c.getRight(), 1e-6);
  }

  @Test
  public void lineLostOnStraight_creepsForward() {
    startRunning();
    controller.onFrame(seen(0), 1, 0);
    Control c = controller.onFrame(lost(50), 1, 50);
    assertEquals(LineSteering.SEARCH_SPEED, c.getLeft(), 1e-6);
    assertEquals(LineSteering.SEARCH_SPEED, c.getRight(), 1e-6);
  }

  @Test
  public void lineNeverSeen_staysStill() {
    startRunning();
    assertTrue(isStop(controller.onFrame(lost(0), 1, 0)));
    assertEquals(LineFollowerState.LINE_LOST, controller.getState());
  }

  @Test
  public void restart_forgetsLastSide() {
    startRunning();
    controller.onFrame(seenRight(0), 1, 0);
    controller.stop(StopReason.USER);
    assertTrue(controller.start());
    assertTrue(isStop(controller.onFrame(lost(50), 1, 50)));
  }

  @Test
  public void lineEnds_afterTimeout() {
    startRunning();
    controller.onFrame(seen(0), 1, 0);
    controller.onFrame(lost(50), 1, 50);
    controller.onFrame(lost(300), 1, 300);
    assertEquals(LineFollowerState.LINE_LOST, controller.getState());
    controller.onFrame(lost(600), 1, 50 + LineFollowerController.LINE_LOST_TIMEOUT_MS);
    assertEquals(LineFollowerState.STOPPED, controller.getState());
    assertEquals(StopReason.LINE_ENDED, controller.getStopReason());
    assertTrue(isStop(controller.onFrame(seen(700), 1, 700)));
  }

  @Test
  public void lineBackInTime_recoversWithSlowerSpeed() {
    startRunning();
    Control normal = controller.onFrame(seen(0), 1, 0);
    controller.onFrame(lost(50), 1, 50);
    Control back = controller.onFrame(seen(100), 1, 100);
    assertEquals(LineFollowerState.RECOVERING, controller.getState());
    assertTrue(back.getLeft() < normal.getLeft());
    controller.onFrame(seen(600), 1, 100 + LineFollowerController.RECOVER_RAMP_MS);
    assertEquals(LineFollowerState.TRACKING, controller.getState());
  }

  @Test
  public void watchdog_stopsOnCameraStall() {
    startRunning();
    assertTrue(controller.check(1000, 1000 - LineFollowerController.CAMERA_TIMEOUT_MS - 1, true));
    assertEquals(LineFollowerState.ERROR, controller.getState());
    assertEquals(StopReason.CAMERA_STALLED, controller.getStopReason());
  }

  @Test
  public void watchdog_stopsOnConnectionLoss() {
    startRunning();
    assertTrue(controller.check(1000, 1000, false));
    assertEquals(StopReason.CONNECTION_LOST, controller.getStopReason());
  }

  @Test
  public void watchdog_endsLineWithoutFrames() {
    startRunning();
    controller.onFrame(lost(0), 1, 0);
    assertTrue(controller.check(LineFollowerController.LINE_LOST_TIMEOUT_MS, 400, true));
    assertEquals(StopReason.LINE_ENDED, controller.getStopReason());
  }

  @Test
  public void watchdog_ignoresWhenNotRunning() {
    controller.onCameraReady();
    assertFalse(controller.check(10_000, 0, false));
    assertEquals(LineFollowerState.READY, controller.getState());
  }

  @Test
  public void stoppedAndErrorStates_neverDrive() {
    startRunning();
    controller.stop(StopReason.USER);
    assertEquals(LineFollowerState.STOPPED, controller.getState());
    assertTrue(isStop(controller.onFrame(seen(0), 1, 0)));
    controller.start();
    controller.stop(StopReason.ERROR);
    assertEquals(LineFollowerState.ERROR, controller.getState());
    assertTrue(isStop(controller.onFrame(seen(10), 1, 10)));
  }

  @Test
  public void restartAfterLineEnded_works() {
    startRunning();
    controller.stop(StopReason.LINE_ENDED);
    assertTrue(controller.start());
    assertEquals(LineFollowerState.TRACKING, controller.getState());
    assertEquals(StopReason.NONE, controller.getStopReason());
  }

  @Test
  public void stateFlags() {
    assertTrue(LineFollowerState.LINE_LOST.isRunning());
    assertTrue(LineFollowerState.LINE_LOST.mayDrive());
    assertTrue(LineFollowerState.PIVOTING.isRunning());
    assertTrue(LineFollowerState.RECOVERING.mayDrive());
    assertFalse(LineFollowerState.STOPPED.isRunning());
  }
}
