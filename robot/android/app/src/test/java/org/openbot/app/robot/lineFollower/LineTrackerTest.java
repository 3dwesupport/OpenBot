package org.openbot.app.robot.lineFollower;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Before;
import org.junit.Test;

public class LineTrackerTest {
  private static final int W = 320;
  private static final int H = 180;
  private static final float[] ROI_Y = {153, 117, 81};

  private LineTracker tracker;
  private LineCandidates c;
  private BirdsEyeMapper topDown;

  @Before
  public void setUp() {
    tracker = new LineTracker();
    c = new LineCandidates();
    topDown = new BirdsEyeMapper(W, H, 65, 0, true);
  }

  /** One blob per ROI at the given x; NaN means no blob in that ROI. */
  private void frame(float bottom, float middle, float top) {
    c.clear(W, H);
    float[] xs = {bottom, middle, top};
    for (int i = 0; i < 3; i++) {
      if (!Float.isNaN(xs[i])) c.add(i, xs[i], ROI_Y[i], 200, 12);
    }
  }

  @Test
  public void centredStraightLine_zeroPositionAndAngle() {
    frame(159.5f, 159.5f, 159.5f);
    LineTrackingResult r = tracker.update(c, topDown, 0);
    assertTrue(r.detected);
    assertEquals(0, r.positionPct, 0.5);
    assertEquals(0, r.angleDeg, 0.5);
    assertEquals(1.0, r.confidence, 1e-9);
    assertEquals(LineTrackingResult.Direction.STRAIGHT, r.direction());
  }

  @Test
  public void lineOnTheRight_positivePosition() {
    frame(239.5f, 239.5f, 239.5f);
    LineTrackingResult r = tracker.update(c, topDown, 0);
    assertEquals(50, r.positionPct, 0.5);
    assertEquals(0.5, r.normalizedError, 0.005);
  }

  @Test
  public void lineBendingRight_positiveAngle() {
    // Top-down: 36 px right per 36 px forward = 45 degrees.
    frame(160, 196, 232);
    LineTrackingResult r = tracker.update(c, topDown, 0);
    assertEquals(45, r.angleDeg, 0.5);
    assertEquals(LineTrackingResult.Direction.RIGHT, r.direction());
    assertEquals(0, r.curveDeg, 0.5);
  }

  @Test
  public void curve_isUpperMinusLowerSegmentAngle() {
    frame(160, 160, 196);
    LineTrackingResult r = tracker.update(c, topDown, 0);
    assertEquals(45, r.curveDeg, 0.5);
  }

  @Test
  public void noBlobs_notDetected() {
    frame(Float.NaN, Float.NaN, Float.NaN);
    LineTrackingResult r = tracker.update(c, topDown, 0);
    assertFalse(r.detected);
    assertEquals(0, r.confidence, 0);
  }

  @Test
  public void onlyTopBlob_isNotEnough() {
    frame(Float.NaN, Float.NaN, 160);
    assertFalse(tracker.update(c, topDown, 0).detected);
  }

  @Test
  public void picksBlobNearestToLastPosition() {
    frame(100, 100, 100);
    tracker.update(c, topDown, 0);
    c.clear(W, H);
    c.add(0, 110, ROI_Y[0], 200, 12);
    c.add(0, 300, ROI_Y[0], 900, 12);
    LineTrackingResult r = tracker.update(c, topDown, 33);
    assertEquals(110, r.centroidX[0], 0.01);
  }

  @Test
  public void bigJump_isRejectedWhileRemembered() {
    frame(60, 60, 60);
    tracker.update(c, topDown, 0);
    frame(300, Float.NaN, Float.NaN);
    assertFalse(tracker.update(c, topDown, 33).detected);
  }

  @Test
  public void afterMemoryExpires_newPositionIsAccepted() {
    frame(60, 60, 60);
    tracker.update(c, topDown, 0);
    frame(300, Float.NaN, Float.NaN);
    long later = LineTracker.MEMORY_MS + 1;
    assertTrue(tracker.update(c, topDown, later).detected);
  }

  @Test
  public void upperRoi_followsTheBlobBelow() {
    c.clear(W, H);
    c.add(0, 100, ROI_Y[0], 200, 12);
    c.add(1, 110, ROI_Y[1], 200, 12);
    c.add(1, 250, ROI_Y[1], 200, 12);
    LineTrackingResult r = tracker.update(c, topDown, 0);
    assertEquals(110, r.centroidX[1], 0.01);
    assertEquals(0.8, r.confidence, 1e-9);
  }

  @Test
  public void fitAngle_needsTwoPoints() {
    assertEquals(0, LineTracker.fitAngle(new double[][] {{5, 5}, null, null}), 0);
  }
}
