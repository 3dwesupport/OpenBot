package org.openbot.app.robot.drawing;

/** An immutable 2D point. Plain Java so the path logic can be unit tested without Android. */
public final class PathPoint {

  public final float x;
  public final float y;

  public PathPoint(float x, float y) {
    this.x = x;
    this.y = y;
  }

  float distanceTo(PathPoint other) {
    return (float) Math.hypot(other.x - x, other.y - y);
  }
}
