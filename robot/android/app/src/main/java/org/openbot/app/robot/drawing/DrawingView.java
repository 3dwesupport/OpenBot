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
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Deque;
import java.util.List;
import org.openbot.app.robot.R;

/**
 * A square grid the user draws a single line on. It stands for a real floor area. The view is
 * see-through, with the live camera image behind it.
 *
 * <p>The line is kept as fractions of the grid, so it survives a change of the view's size.
 */
public class DrawingView extends View {

  public interface OnDrawingChangedListener {
    void onDrawingChanged();
  }

  private static final int GRID_CELLS = 8;
  private static final float CORNER_RADIUS_DP = 12f;
  private static final float LINE_WIDTH_DP = 4f;
  private static final float GRID_LINE_WIDTH_DP = 1f;
  private static final int GRID_LINE_ALPHA = 140;
  // White around the line and the dots, to see them on any camera image.
  private static final float OUTLINE_DP = 2f;
  private static final float START_RADIUS_DP = 7f;
  private static final float ROBOT_SIZE_DP = 12f;
  // Shorter strokes, as fractions of the grid, are accidental touches.
  private static final float MIN_STROKE_LENGTH = 0.03f;

  private final Paint gridPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint whitePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint borderPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint outlinePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint linePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint trailPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint startPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint endPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint robotPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Path corners = new Path();
  private final float density;

  private final RectF gridBounds = new RectF();
  // Never changed, only replaced, so the history can share it. Empty until the user has drawn.
  private List<PathPoint> stroke = Collections.emptyList();
  private final Deque<List<PathPoint>> undoStates = new ArrayDeque<>();
  private final Deque<List<PathPoint>> redoStates = new ArrayDeque<>();
  @Nullable private List<PathPoint> currentStroke;

  private float areaSizeM = 1f;
  /** Where the robot has been, as fractions of the grid. */
  private final List<PathPoint> trail = new ArrayList<>();

  private float robotHeading;

  private boolean drawingEnabled = true;
  @Nullable private OnDrawingChangedListener listener;

  public DrawingView(Context context, @Nullable AttributeSet attrs) {
    super(context, attrs);

    density = getResources().getDisplayMetrics().density;
    // Covers the corners of the square camera image.
    whitePaint.setColor(ContextCompat.getColor(context, android.R.color.white));

    gridPaint.setStyle(Paint.Style.STROKE);
    gridPaint.setStrokeWidth(GRID_LINE_WIDTH_DP * density);
    gridPaint.setColor(ContextCompat.getColor(context, android.R.color.white));
    gridPaint.setAlpha(GRID_LINE_ALPHA);

    borderPaint.setStyle(Paint.Style.STROKE);
    borderPaint.setStrokeWidth(2 * GRID_LINE_WIDTH_DP * density);
    borderPaint.setColor(ContextCompat.getColor(context, R.color.drawing_grid));

    linePaint.setStyle(Paint.Style.STROKE);
    linePaint.setStrokeWidth(LINE_WIDTH_DP * density);
    linePaint.setStrokeCap(Paint.Cap.ROUND);
    linePaint.setStrokeJoin(Paint.Join.ROUND);
    linePaint.setColor(ContextCompat.getColor(context, R.color.drawing_blue));

    outlinePaint.set(linePaint);
    outlinePaint.setStrokeWidth((LINE_WIDTH_DP + 2 * OUTLINE_DP) * density);
    outlinePaint.setColor(ContextCompat.getColor(context, android.R.color.white));

    trailPaint.set(linePaint);
    trailPaint.setStrokeWidth(LINE_WIDTH_DP * density / 2);
    trailPaint.setColor(ContextCompat.getColor(context, R.color.green));

    endPaint.setColor(ContextCompat.getColor(context, R.color.drawing_end));
    startPaint.setColor(ContextCompat.getColor(context, R.color.drawing_start));
    robotPaint.setColor(ContextCompat.getColor(context, R.color.indicator));
  }

  public void setOnDrawingChangedListener(@Nullable OnDrawingChangedListener listener) {
    this.listener = listener;
  }

  public void setDrawingEnabled(boolean enabled) {
    drawingEnabled = enabled;
    currentStroke = null;
    invalidate();
  }

  /** The line in drawing order, as fractions of the grid with y pointing down. */
  public List<PathPoint> getStroke() {
    return new ArrayList<>(stroke);
  }

  public void setStroke(List<PathPoint> newStroke) {
    stroke = new ArrayList<>(newStroke);
    undoStates.clear();
    redoStates.clear();
    onChanged();
  }

  public boolean hasStroke() {
    return !stroke.isEmpty();
  }

  public boolean canUndo() {
    return !undoStates.isEmpty();
  }

  public boolean canRedo() {
    return !redoStates.isEmpty();
  }

  public void undo() {
    if (!canUndo()) return;
    redoStates.push(stroke);
    stroke = undoStates.pop();
    onChanged();
  }

  public void redo() {
    if (!canRedo()) return;
    undoStates.push(stroke);
    stroke = redoStates.pop();
    onChanged();
  }

  public void clear() {
    if (hasStroke()) replaceStroke(Collections.emptyList());
  }

  private void replaceStroke(List<PathPoint> newStroke) {
    undoStates.push(stroke);
    redoStates.clear();
    stroke = newStroke;
    onChanged();
  }

  private void onChanged() {
    clearTrail();
    if (listener != null) listener.onDrawingChanged();
  }

  /** The grid stands for a floor area of this size. */
  public void setAreaSize(float areaSizeM) {
    this.areaSizeM = areaSizeM;
    clearTrail();
  }

  public void clearTrail() {
    trail.clear();
    invalidate();
  }

  /**
   * Shows where the robot is, and leaves a trail behind it.
   *
   * @param x meters to the right of the line's start
   * @param y meters up from the line's start
   * @param heading radians to the right of up
   */
  public void setRobot(float x, float y, float heading) {
    if (stroke.isEmpty()) return;
    trail.add(toFraction(x, y));
    robotHeading = heading;
    invalidate();
  }

  private PathPoint toFraction(float x, float y) {
    PathPoint start = stroke.get(0);
    return new PathPoint(start.x + x / areaSizeM, start.y - y / areaSizeM);
  }

  @Override
  protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
    float side = Math.max(1f, Math.min(width, height));
    float left = (width - side) / 2f;
    float top = (height - side) / 2f;
    gridBounds.set(left, top, left + side, top + side);

    float radius = CORNER_RADIUS_DP * density;
    corners.reset();
    corners.setFillType(Path.FillType.EVEN_ODD);
    corners.addRect(0f, 0f, width, height, Path.Direction.CW);
    corners.addRoundRect(gridBounds, radius, radius, Path.Direction.CW);
  }

  @Override
  public boolean onTouchEvent(MotionEvent event) {
    if (!drawingEnabled) return false;

    switch (event.getActionMasked()) {
      case MotionEvent.ACTION_DOWN:
        currentStroke = new ArrayList<>();
        addTouch(event.getX(), event.getY());
        break;
      case MotionEvent.ACTION_MOVE:
        if (currentStroke == null) return false;
        // Android bundles several finger positions into one event.
        for (int i = 0; i < event.getHistorySize(); i++) {
          addTouch(event.getHistoricalX(i), event.getHistoricalY(i));
        }
        addTouch(event.getX(), event.getY());
        break;
      case MotionEvent.ACTION_UP:
        performClick();
        finishStroke();
        break;
      case MotionEvent.ACTION_CANCEL:
        currentStroke = null;
        break;
      default:
        return true;
    }
    invalidate();
    return true;
  }

  private void addTouch(float x, float y) {
    currentStroke.add(
        new PathPoint(
            clampToGrid((x - gridBounds.left) / gridBounds.width()),
            clampToGrid((y - gridBounds.top) / gridBounds.height())));
  }

  private void finishStroke() {
    if (currentStroke == null) return;
    List<PathPoint> finished = currentStroke;
    currentStroke = null;
    float length = 0f;
    for (int i = 1; i < finished.size(); i++) {
      length += finished.get(i - 1).distanceTo(finished.get(i));
    }
    // A touch by accident must not replace the drawing.
    if (length >= MIN_STROKE_LENGTH) replaceStroke(finished);
  }

  @Override
  public boolean performClick() {
    return super.performClick();
  }

  @Override
  protected void onDraw(Canvas canvas) {
    drawGridLines(canvas);
    canvas.drawPath(corners, whitePaint);
    float radius = CORNER_RADIUS_DP * density;
    canvas.drawRoundRect(gridBounds, radius, radius, borderPaint);
    if (currentStroke != null) {
      drawLine(canvas, currentStroke);
    } else if (hasStroke()) {
      drawLine(canvas, stroke);
      drawEnd(canvas);
      drawStart(canvas);
    }
    if (!trail.isEmpty()) {
      canvas.drawPath(toScreen(trail), trailPaint);
      PathPoint robot = trail.get(trail.size() - 1);
      drawArrow(
          canvas,
          screenX(robot),
          screenY(robot),
          robotHeading,
          ROBOT_SIZE_DP * density,
          robotPaint);
    }
  }

  private void drawLine(Canvas canvas, List<PathPoint> points) {
    Path path = toScreen(points);
    canvas.drawPath(path, outlinePaint);
    canvas.drawPath(path, linePaint);
  }

  private void drawDot(Canvas canvas, float x, float y, Paint paint) {
    float radius = START_RADIUS_DP * density;
    canvas.drawCircle(x, y, radius + OUTLINE_DP * density, whitePaint);
    canvas.drawCircle(x, y, radius, paint);
  }

  private void drawEnd(Canvas canvas) {
    PathPoint end = stroke.get(stroke.size() - 1);
    drawDot(canvas, screenX(end), screenY(end), endPaint);
  }

  /** A dot with an arrow for the direction the robot has to face. */
  private void drawStart(Canvas canvas) {
    float radius = START_RADIUS_DP * density;
    float x = screenX(stroke.get(0));
    float y = screenY(stroke.get(0));
    drawDot(canvas, x, y, startPaint);
    if (!trail.isEmpty()) return;
    float heading = PathPlanner.startHeading(stroke, areaSizeM);
    float arrowX = x + 3 * radius * (float) Math.sin(heading);
    float arrowY = y - 3 * radius * (float) Math.cos(heading);
    // The arrow is on top of the line, so it needs an outline too.
    drawArrow(canvas, arrowX, arrowY, heading, 1.6f * radius, whitePaint);
    drawArrow(canvas, arrowX, arrowY, heading, radius, startPaint);
  }

  private void drawArrow(Canvas canvas, float x, float y, float heading, float size, Paint paint) {
    Path arrow = new Path();
    arrow.moveTo(0f, -size);
    arrow.lineTo(0.7f * size, 0.8f * size);
    arrow.lineTo(0f, 0.4f * size);
    arrow.lineTo(-0.7f * size, 0.8f * size);
    arrow.close();
    canvas.save();
    canvas.translate(x, y);
    canvas.rotate((float) Math.toDegrees(heading));
    canvas.drawPath(arrow, paint);
    canvas.restore();
  }

  private void drawGridLines(Canvas canvas) {
    float cellSize = gridBounds.width() / GRID_CELLS;
    for (int i = 0; i <= GRID_CELLS; i++) {
      float x = gridBounds.left + i * cellSize;
      float y = gridBounds.top + i * cellSize;
      canvas.drawLine(x, gridBounds.top, x, gridBounds.bottom, gridPaint);
      canvas.drawLine(gridBounds.left, y, gridBounds.right, y, gridPaint);
    }
  }

  private Path toScreen(List<PathPoint> points) {
    Path screenPath = new Path();
    for (int i = 0; i < points.size(); i++) {
      PathPoint point = points.get(i);
      if (i == 0) {
        screenPath.moveTo(screenX(point), screenY(point));
      } else {
        screenPath.lineTo(screenX(point), screenY(point));
      }
    }
    return screenPath;
  }

  private float screenX(PathPoint point) {
    return gridBounds.left + point.x * gridBounds.width();
  }

  private float screenY(PathPoint point) {
    return gridBounds.top + point.y * gridBounds.height();
  }

  private static float clampToGrid(float fraction) {
    return Math.max(0f, Math.min(1f, fraction));
  }
}
