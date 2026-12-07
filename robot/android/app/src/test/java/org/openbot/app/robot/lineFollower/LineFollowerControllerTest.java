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

  @Test
  public void lineLost_stopsMotorsAtOnce() {
    startRunning();
    controller.onFrame(seen(0), 1, 0);
    assertTrue(isStop(controller.onFrame(lost(50), 1, 50)));
    assertEquals(LineFollowerState.LINE_LOST, controller.getState());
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
    assertFalse(LineFollowerState.LINE_LOST.mayDrive());
    assertTrue(LineFollowerState.RECOVERING.mayDrive());
    assertFalse(LineFollowerState.STOPPED.isRunning());
  }
}
