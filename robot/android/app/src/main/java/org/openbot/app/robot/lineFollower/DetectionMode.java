package org.openbot.app.robot.lineFollower;

/** COLOR uses an HSV range; CONTRAST uses brightness against the nearby floor. */
public enum DetectionMode {
  COLOR,
  CONTRAST;

  public static DetectionMode fromName(String name) {
    for (DetectionMode mode : values()) {
      if (mode.name().equals(name)) return mode;
    }
    return COLOR;
  }
}
