package org.openbot.app.robot.drawing;

import static org.junit.Assert.assertEquals;

import org.junit.Test;

public class JumpFilterTest {

  private static final long FRAME_NS = 33_000_000L;

  private final JumpFilter filter = new JumpFilter();
  private long timeNs = 0;

  @Test
  public void normalDriving_isNotChanged() {
    for (int i = 0; i < 100; i++) assertPosition(0.01f * i, 0.03f * i, next(0.01f * i, 0.03f * i));
  }

  @Test
  public void jump_isTakenOut_andDrivingGoesOn() {
    next(0f, 1f);

    assertPosition(0f, 1f, next(-0.5f, 0.4f));
    assertPosition(0f, 1.02f, next(-0.5f, 0.42f));
    // And back.
    assertPosition(0f, 1.02f, next(0f, 1.02f));
  }

  @Test
  public void longGapBetweenFrames_isNotAJump() {
    next(0f, 0f);
    timeNs += 9 * FRAME_NS;

    assertPosition(0f, 0.3f, next(0f, 0.3f));
  }

  @Test
  public void carriedAway_isStillSeen() {
    next(0f, 0f);
    PathPoint seen = null;
    for (int i = 1; i <= 10; i++) seen = next(0.2f * i, 0f);

    assertEquals(1.8f, seen.x, 0.01f);
  }

  @Test
  public void afterLosingThePosition_theNewOneCounts() {
    next(0f, 0f);
    filter.resume();

    assertPosition(0.5f, 0f, next(0.5f, 0f));
  }

  private PathPoint next(float x, float y) {
    timeNs += FRAME_NS;
    return filter.filter(new PathPoint(x, y), timeNs);
  }

  private static void assertPosition(float x, float y, PathPoint actual) {
    assertEquals(x, actual.x, 1e-4f);
    assertEquals(y, actual.y, 1e-4f);
  }
}
