package org.openbot.app.robot.lineFollower;

/** Maps preview pixels to analysis image pixels; both are 16:9 with the same view. */
public final class PreviewMapper {
  private final float scale;
  private final float offsetX;
  private final float offsetY;
  private final int imageWidth;
  private final int imageHeight;
  private final boolean mirrored;

  public PreviewMapper(
      int viewWidth,
      int viewHeight,
      int imageWidth,
      int imageHeight,
      boolean fitStart,
      boolean mirrored) {
    this.imageWidth = imageWidth;
    this.imageHeight = imageHeight;
    this.mirrored = mirrored;
    scale = Math.min(viewWidth / (float) imageWidth, viewHeight / (float) imageHeight);
    float shownWidth = imageWidth * scale;
    float shownHeight = imageHeight * scale;
    offsetX = fitStart ? 0 : (viewWidth - shownWidth) / 2f;
    offsetY = fitStart ? 0 : (viewHeight - shownHeight) / 2f;
  }

  /** Returns {x, y} in image pixels, or null when the point is outside the picture. */
  public float[] viewToImage(float viewX, float viewY) {
    float x = (viewX - offsetX) / scale;
    float y = (viewY - offsetY) / scale;
    if (x < 0 || y < 0 || x >= imageWidth || y >= imageHeight) return null;
    if (mirrored) x = imageWidth - 1 - x;
    return new float[] {x, y};
  }

  public float[] imageToView(float imageX, float imageY) {
    float x = mirrored ? imageWidth - 1 - imageX : imageX;
    return new float[] {x * scale + offsetX, imageY * scale + offsetY};
  }

  public float getScale() {
    return scale;
  }
}
