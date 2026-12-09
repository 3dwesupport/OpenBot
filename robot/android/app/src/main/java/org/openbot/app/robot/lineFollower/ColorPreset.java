package org.openbot.app.robot.lineFollower;

/** Default HSV ranges per line colour; CUSTOM comes from the RGB colour the user enters. */
public enum ColorPreset {
  BLACK(new HsvRange(0, 179, 0, 255, 0, 70)),
  WHITE(new HsvRange(0, 179, 0, 50, 180, 255)),
  RED(new HsvRange(170, 10, 100, 255, 70, 255)),
  GREEN(new HsvRange(40, 85, 80, 255, 50, 255)),
  BLUE(new HsvRange(95, 130, 80, 255, 50, 255)),
  YELLOW(new HsvRange(20, 35, 100, 255, 100, 255)),
  // No fixed range: it is made from the RGB colour the user enters.
  CUSTOM(null);

  private final HsvRange range;

  ColorPreset(HsvRange range) {
    this.range = range;
  }

  /** Null for CUSTOM; use LineFollowerSettings.activeRange() instead. */
  public HsvRange getRange() {
    return range;
  }

  /** Line is darker than the floor; used by contrast mode. */
  public boolean isDarkLine() {
    return this != WHITE;
  }

  public static ColorPreset fromName(String name) {
    for (ColorPreset preset : values()) {
      if (preset.name().equals(name)) return preset;
    }
    return BLACK;
  }
}
