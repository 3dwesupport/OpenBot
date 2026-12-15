package org.openbot.app.robot.drawing;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.util.AttributeSet;
import android.view.MotionEvent;
import android.view.View;
import androidx.annotation.Nullable;
import androidx.core.content.ContextCompat;
import java.util.ArrayList;
import java.util.List;
import org.openbot.app.robot.R;

/**
 * A square grid the user draws a single line on. The grid stands for a real floor area, so a pixel
 * on screen maps to a fixed distance for the robot.
 */
public class DrawingView extends View {

  public interface OnStrokeFinishedListener {
    void onStrokeFinished();
  }

  private static final float GRID_MARGIN_DP = 16f;
  private static final float LINE_WIDTH_DP = 4f;
  private static final float GRID_LINE_WIDTH_DP = 1f;
  private static final float ROBOT_DOT_RADIUS_DP = 6f;

  private final Paint gridPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint backgroundPaint = new Paint();
  private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint trailPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint robotPaint = new Paint(Paint.ANTI_ALIAS_FLAG);

  private final RectF gridBounds = new RectF();
  private final List<PathPoint> stroke = new ArrayList<>();
  private final Path strokePath = new Path();
  private final Path trailPath = new Path();

  private int gridCells = 5;
  private float cellSizeMeters = 0.2f;
  private boolean drawingEnabled = true;
  private boolean hasRobotPosition = false;
  private float robotX;
  private float robotY;
  @Nullable private OnStrokeFinishedListener onStrokeFinishedListener;

  public DrawingView(Context context, @Nullable AttributeSet attrs) {
    super(context, attrs);

    float density = getResources().getDisplayMetrics().density;
    backgroundPaint.setColor(ContextCompat.getColor(context, R.color.semi_transparent));

    gridPaint.setStyle(Paint.Style.STROKE);
    gridPaint.setStrokeWidth(GRID_LINE_WIDTH_DP * density);
    gridPaint.setColor(ContextCompat.getColor(context, R.color.lightGray));

    strokePaint.setStyle(Paint.Style.STROKE);
    strokePaint.setStrokeWidth(LINE_WIDTH_DP * density);
    strokePaint.setStrokeCap(Paint.Cap.ROUND);
    strokePaint.setStrokeJoin(Paint.Join.ROUND);
    strokePaint.setColor(ContextCompat.getColor(context, R.color.openBotBlue));

    trailPaint.set(strokePaint);
    trailPaint.setColor(ContextCompat.getColor(context, R.color.green));

    robotPaint.setColor(ContextCompat.getColor(context, R.color.yellow));
  }

  /** The drawing area covers {@code cells} x {@code cells} squares of {@code cellSizeMeters}. */
  public void setGrid(int cells, float cellSizeMeters) {
    this.gridCells = cells;
    this.cellSizeMeters = cellSizeMeters;
    clear();
  }

  public void setOnStrokeFinishedListener(@Nullable OnStrokeFinishedListener listener) {
    onStrokeFinishedListener = listener;
  }

  public void setDrawingEnabled(boolean enabled) {
    drawingEnabled = enabled;
  }

  /** The stroke in view pixels, in drawing order. Empty until the user has drawn. */
  public List<PathPoint> getStroke() {
    return new ArrayList<>(stroke);
  }

  public float getMetersPerPixel() {
    return gridCells * cellSizeMeters / gridBounds.width();
  }

  /** Forgets the stroke and the robot's trail. */
  public void clear() {
    stroke.clear();
    strokePath.reset();
    clearTrail();
  }

  public void clearTrail() {
    trailPath.reset();
    hasRobotPosition = false;
    invalidate();
  }

  /**
   * Shows where the robot is, and leaves a trail behind it.
   *
   * @param x meters to the right of the stroke's start
   * @param y meters forward of the stroke's start
   */
  public void setRobotPosition(float x, float y) {
    if (stroke.isEmpty()) return;

    PathPoint start = stroke.get(0);
    float metersPerPixel = getMetersPerPixel();
    robotX = start.x + x / metersPerPixel;
    robotY = start.y - y / metersPerPixel;
    if (hasRobotPosition) {
      trailPath.lineTo(robotX, robotY);
    } else {
      trailPath.moveTo(robotX, robotY);
      hasRobotPosition = true;
    }
    invalidate();
  }

  @Override
  protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
    float margin = GRID_MARGIN_DP * getResources().getDisplayMetrics().density;
    float side = Math.min(width, height) - 2 * margin;
    float left = (width - side) / 2f;
    float top = (height - side) / 2f;
    gridBounds.set(left, top, left + side, top + side);
    clear();
  }

  @Override
  public boolean onTouchEvent(MotionEvent event) {
    if (!drawingEnabled) return false;

    float x = clamp(event.getX(), gridBounds.left, gridBounds.right);
    float y = clamp(event.getY(), gridBounds.top, gridBounds.bottom);
    switch (event.getActionMasked()) {
      case MotionEvent.ACTION_DOWN:
        clear();
        stroke.add(new PathPoint(x, y));
        strokePath.moveTo(x, y);
        break;
      case MotionEvent.ACTION_MOVE:
        stroke.add(new PathPoint(x, y));
        strokePath.lineTo(x, y);
        break;
      case MotionEvent.ACTION_UP:
        performClick();
        if (onStrokeFinishedListener != null) onStrokeFinishedListener.onStrokeFinished();
        break;
      case MotionEvent.ACTION_CANCEL:
        clear();
        break;
      default:
        return false;
    }
    invalidate();
    return true;
  }

  @Override
  public boolean performClick() {
    return super.performClick();
  }

  @Override
  protected void onDraw(Canvas canvas) {
    canvas.drawRect(gridBounds, backgroundPaint);
    drawGridLines(canvas);
    canvas.drawPath(strokePath, strokePaint);
    canvas.drawPath(trailPath, trailPaint);
    if (hasRobotPosition) {
      canvas.drawCircle(
          robotX,
          robotY,
          ROBOT_DOT_RADIUS_DP * getResources().getDisplayMetrics().density,
          robotPaint);
    }
  }

  private void drawGridLines(Canvas canvas) {
    float cellSizePx = gridBounds.width() / gridCells;
    for (int i = 0; i <= gridCells; i++) {
      float offset = i * cellSizePx;
      canvas.drawLine(
          gridBounds.left + offset,
          gridBounds.top,
          gridBounds.left + offset,
          gridBounds.bottom,
          gridPaint);
      canvas.drawLine(
          gridBounds.left,
          gridBounds.top + offset,
          gridBounds.right,
          gridBounds.top + offset,
          gridPaint);
    }
  }

  private static float clamp(float value, float min, float max) {
    return Math.max(min, Math.min(max, value));
  }
}
