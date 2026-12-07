package org.openbot.app.robot.lineFollower;

/** All saved Line Follower settings. Plain data; copy() before handing to another thread. */
public class LineFollowerSettings {
  public enum CameraView {
    TILTED_FORWARD,
    LOOKING_DOWN;

    public static CameraView fromName(String name) {
      for (CameraView view : values()) {
        if (view.name().equals(name)) return view;
      }
      return TILTED_FORWARD;
    }
  }

  public static final int[] TILT_OPTIONS_DEG = {0, 15, 30};
  public static final int DEFAULT_SENSITIVITY = 50;
  public static final int DEFAULT_MIN_CONTOUR_AREA = 60;
  public static final int MAX_MIN_CONTOUR_AREA = 1000;
  public static final int[] DEFAULT_ROI_CENTERS_PCT = {85, 65, 45};
  public static final int DEFAULT_ROI_HEIGHT_PCT = 12;
  // Above SpeedLimiter.STOP_FPS so the setting alone never stops the robot.
  public static final int MIN_MAX_FPS = 8;

  public DetectionMode mode = DetectionMode.COLOR;
  public ColorPreset preset = ColorPreset.BLACK;
  public HsvRange customRange = ColorPreset.CUSTOM.getRange();
  public int sensitivity = DEFAULT_SENSITIVITY;
  public int minContourArea = DEFAULT_MIN_CONTOUR_AREA;
  public CameraView cameraView = CameraView.TILTED_FORWARD;
  public int tiltDeg = 15;
  // ROI centres (bottom, middle, top) and height, in % of the image height.
  public int[] roiCentersPct = DEFAULT_ROI_CENTERS_PCT.clone();
  public int roiHeightPct = DEFAULT_ROI_HEIGHT_PCT;

  // Steering: simple = angle and position weights (+ optional D); PID = advanced.
  public LineSteering.Mode steeringMode = LineSteering.Mode.SIMPLE;
  public double kAngle = 1.0;
  public double kPos = 0.3;
  public double kD = 0;
  public double kp = 0.6;
  public double ki = 0;
  public double kd = 0;
  // Speeds are wheel commands from -1 to 1, before the speed mode multiplier.
  public double baseSpeed = 0.5;
  public double steeringGain = 1.0;
  public double maxCorrection = 0.6;
  public double minSpeed = -0.2;
  public double maxSpeed = 1.0;
  public int maxFps = 20;

  // Calibration samples; null until calibrated.
  public HsvStats lineSample;
  public HsvStats floorSample;

  public boolean isCalibrated() {
    return lineSample != null && floorSample != null;
  }

  /** HSV range used for colour mode. */
  public HsvRange activeRange() {
    return preset == ColorPreset.CUSTOM ? customRange : preset.getRange();
  }

  /** Line darker than the floor; from calibration when available. */
  public boolean isDarkLine() {
    if (isCalibrated()) return lineSample.meanV < floorSample.meanV;
    return preset.isDarkLine();
  }

  public double contrastOffset() {
    if (isCalibrated()) {
      return HsvCalibrator.calibrate(lineSample, floorSample, sensitivity).contrastOffset;
    }
    return HsvCalibrator.defaultContrastOffset(sensitivity);
  }

  /** Recomputes the custom range from the saved samples, e.g. after a sensitivity change. */
  public void applyCalibration() {
    if (!isCalibrated()) return;
    customRange = HsvCalibrator.calibrate(lineSample, floorSample, sensitivity).range;
    preset = ColorPreset.CUSTOM;
  }

  /** Fills the pixel rows of each ROI for an image of the given height. */
  public void roiRows(int imageHeight, int[] top, int[] bottom) {
    for (int i = 0; i < LineCandidates.ROI_COUNT; i++) {
      double center = imageHeight * roiCentersPct[i] / 100.0;
      double half = imageHeight * roiHeightPct / 200.0;
      top[i] = (int) Math.max(0, Math.round(center - half));
      bottom[i] = (int) Math.min(imageHeight, Math.round(center + half));
    }
  }

  public String roiToCsv() {
    return roiCentersPct[0] + "," + roiCentersPct[1] + "," + roiCentersPct[2] + "," + roiHeightPct;
  }

  /** Reads ROIs; keeps them ordered bottom to top and inside the image, else uses defaults. */
  public void roiFromCsv(String csv) {
    roiCentersPct = DEFAULT_ROI_CENTERS_PCT.clone();
    roiHeightPct = DEFAULT_ROI_HEIGHT_PCT;
    if (csv == null) return;
    String[] p = csv.split(",");
    if (p.length != 4) return;
    try {
      int bottom = Integer.parseInt(p[0]);
      int middle = Integer.parseInt(p[1]);
      int top = Integer.parseInt(p[2]);
      int height = Integer.parseInt(p[3]);
      if (bottom > middle && middle > top && top >= 0 && bottom <= 100 && height >= 2) {
        roiCentersPct = new int[] {bottom, middle, top};
        roiHeightPct = Math.min(30, height);
      }
    } catch (NumberFormatException e) {
      // Keep defaults.
    }
  }

  public String steeringToCsv() {
    return steeringMode.name()
        + ","
        + kAngle
        + ","
        + kPos
        + ","
        + kD
        + ","
        + kp
        + ","
        + ki
        + ","
        + kd
        + ","
        + baseSpeed
        + ","
        + steeringGain
        + ","
        + maxCorrection
        + ","
        + minSpeed
        + ","
        + maxSpeed
        + ","
        + maxFps;
  }

  /** Reads steering values; keeps defaults when the text is missing or broken. */
  public void steeringFromCsv(String csv) {
    if (csv == null) return;
    String[] p = csv.split(",");
    if (p.length != 13) return;
    try {
      LineSteering.Mode mode = LineSteering.Mode.fromName(p[0]);
      double[] v = new double[12];
      for (int i = 0; i < 12; i++) v[i] = Double.parseDouble(p[i + 1]);
      steeringMode = mode;
      kAngle = v[0];
      kPos = v[1];
      kD = v[2];
      kp = v[3];
      ki = v[4];
      kd = v[5];
      baseSpeed = v[6];
      steeringGain = v[7];
      maxCorrection = v[8];
      minSpeed = v[9];
      maxSpeed = v[10];
      maxFps = (int) v[11];
      clampSteering();
    } catch (NumberFormatException e) {
      // Keep defaults.
    }
  }

  /** Keeps steering values inside the ranges the UI offers. */
  public void clampSteering() {
    kAngle = clamp(kAngle, 0, 3);
    kPos = clamp(kPos, 0, 3);
    kD = clamp(kD, 0, 1);
    kp = clamp(kp, 0, 3);
    ki = clamp(ki, 0, 2);
    kd = clamp(kd, 0, 1);
    baseSpeed = clamp(baseSpeed, 0, 1);
    steeringGain = clamp(steeringGain, 0.2, 2);
    maxCorrection = clamp(maxCorrection, 0.1, 1);
    maxSpeed = clamp(maxSpeed, 0.1, 1);
    minSpeed = clamp(minSpeed, -1, maxSpeed);
    maxFps = (int) clamp(maxFps, MIN_MAX_FPS, 30);
  }

  private static double clamp(double value, double min, double max) {
    return Math.max(min, Math.min(max, value));
  }

  public BirdsEyeMapper birdsEyeMapper(int imageWidth, int imageHeight) {
    return new BirdsEyeMapper(
        imageWidth,
        imageHeight,
        BirdsEyeMapper.DEFAULT_HFOV_DEG,
        tiltDeg,
        cameraView == CameraView.LOOKING_DOWN);
  }

  public static int clampTilt(int tiltDeg) {
    int best = TILT_OPTIONS_DEG[0];
    for (int option : TILT_OPTIONS_DEG) {
      if (Math.abs(option - tiltDeg) < Math.abs(best - tiltDeg)) best = option;
    }
    return best;
  }

  public LineFollowerSettings copy() {
    LineFollowerSettings c = new LineFollowerSettings();
    c.mode = mode;
    c.preset = preset;
    c.customRange = customRange;
    c.sensitivity = sensitivity;
    c.minContourArea = minContourArea;
    c.cameraView = cameraView;
    c.tiltDeg = tiltDeg;
    c.roiCentersPct = roiCentersPct.clone();
    c.roiHeightPct = roiHeightPct;
    c.steeringMode = steeringMode;
    c.kAngle = kAngle;
    c.kPos = kPos;
    c.kD = kD;
    c.kp = kp;
    c.ki = ki;
    c.kd = kd;
    c.baseSpeed = baseSpeed;
    c.steeringGain = steeringGain;
    c.maxCorrection = maxCorrection;
    c.minSpeed = minSpeed;
    c.maxSpeed = maxSpeed;
    c.maxFps = maxFps;
    c.lineSample = lineSample;
    c.floorSample = floorSample;
    return c;
  }
}
