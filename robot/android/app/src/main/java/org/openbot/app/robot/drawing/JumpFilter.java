package org.openbot.app.robot.drawing;

/**
 * Takes out sudden jumps of the camera position. ARCore corrects its map now and then, which moves
 * the position within one frame although the robot didn't move.
 */
final class JumpFilter {

  // Faster than any robot can drive.
  private static final float MAX_SPEED_MPS = 2f;
  private static final float NOISE_M = 0.03f;

  private PathPoint last;
  private long lastNs;
  private float offsetX;
  private float offsetY;
  private boolean wasJump;

  /** Call after the position was lost, as the robot may have moved meanwhile. */
  void resume() {
    last = null;
  }

  PathPoint filter(PathPoint position, long timestampNs) {
    if (last != null) {
      float limit = NOISE_M + MAX_SPEED_MPS * (timestampNs - lastNs) / 1e9f;
      boolean isJump = last.distanceTo(position) > limit;
      // Several in a row are a real movement, for example somebody carrying the robot away.
      if (isJump && !wasJump) {
        offsetX += last.x - position.x;
        offsetY += last.y - position.y;
      }
      wasJump = isJump;
    }
    last = position;
    lastNs = timestampNs;
    return new PathPoint(position.x + offsetX, position.y + offsetY);
  }
}
