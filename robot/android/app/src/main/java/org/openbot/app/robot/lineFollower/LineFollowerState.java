package org.openbot.app.robot.lineFollower;

/** Line Follower states; motors may only move while running (see isRunning). */
public enum LineFollowerState {
  IDLE,
  CALIBRATING,
  READY,
  TRACKING,
  LINE_LOST,
  PIVOTING,
  CORNER_TURN,
  RECOVERING,
  STOPPED,
  ERROR;

  public boolean isRunning() {
    return this == TRACKING
        || this == LINE_LOST
        || this == PIVOTING
        || this == CORNER_TURN
        || this == RECOVERING;
  }

  /** Why the robot stopped. */
  public enum StopReason {
    NONE,
    USER,
    PAUSED,
    LINE_ENDED,
    CAMERA_STALLED,
    CONNECTION_LOST,
    LOW_FPS,
    MANUAL_OVERRIDE,
    ERROR
  }
}
