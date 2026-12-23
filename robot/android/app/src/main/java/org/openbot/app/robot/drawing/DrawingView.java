package org.openbot.app.robot.drawing;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.Rect;
import android.graphics.RectF;
import android.util.AttributeSet;
import android.view.MotionEvent;
import android.view.View;
import androidx.annotation.Nullable;
import androidx.core.content.ContextCompat;
import androidx.core.math.MathUtils;
import androidx.core.view.ViewCompat;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Deque;
import java.util.List;
import org.openbot.app.robot.R;

// A see-through square grid over the camera image, to draw one line on.
public class DrawingView extends View {

  public interface OnDrawingChangedListener {
    void onDrawingChanged();
  }

  private static final float GRID_CELL_M = 0.5f;
  private static final float LINE_WIDTH_DP = 6f;
  private static final float GRID_LINE_WIDTH_DP = 1f;
  private static final int GRID_LINE_ALPHA = 90;
  // Darkens the camera image, to see the white line on a bright floor.
  private static final int DIM_ALPHA = 77;
  private static final int LINE_OUTLINE_ALPHA = 90;
  // The line is fainter while the robot drives over it.
  private static final int PLANNED_LINE_ALPHA = 115;
  private static final float LINE_OUTLINE_DP = 1f;
  private static final float MARKER_OUTLINE_DP = 4f;
  private static final float END_RADIUS_DP = 6f;
  private static final float ROBOT_RADIUS_DP = 14f;
  private static final float ARROW_SIZE_DP = 9f;
  // Shorter strokes are accidental touches.
  private static final float MIN_STROKE_LENGTH = 0.03f;

  private final Paint gridPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint whitePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint borderPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint outlinePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint linePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint endPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint robotPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Path corners = new Path();
  private final float cornerRadius;
  private final float density;

  private final RectF gridBounds = new RectF();
  // Always replaced, never changed, as the history shares it.
  private List<PathPoint> stroke = Collections.emptyList();
  private final Deque<List<PathPoint>> undoStates = new ArrayDeque<>();
  private final Deque<List<PathPoint>> redoStates = new ArrayDeque<>();
  @Nullable private List<PathPoint> currentStroke;

  private float areaSizeM = 1f;
  // In between two sizes while the size wheel turns.
  private float gridSizeM = 1f;
  private final List<PathPoint> trail = new ArrayList<>();

  private float robotHeading;

  private boolean drawingEnabled = true;
  @Nullable private OnDrawingChangedListener listener;

  public DrawingView(Context context, @Nullable AttributeSet attrs) {
    super(context, attrs);

    density = getResources().getDisplayMetrics().density;
    cornerRadius = getResources().getDimension(R.dimen.drawing_grid_corner_radius);
    // Covers the corners of the camera image.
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
    linePaint.setColor(ContextCompat.getColor(context, android.R.color.white));

    outlinePaint.set(linePaint);
    outlinePaint.setStrokeWidth((LINE_WIDTH_DP + 2 * LINE_OUTLINE_DP) * density);
    outlinePaint.setColor(ContextCompat.getColor(context, android.R.color.black));

    endPaint.setColor(ContextCompat.getColor(context, R.color.black_text));
    robotPaint.setColor(ContextCompat.getColor(context, R.color.drawing_blue));
  }

  public void setOnDrawingChangedListener(@Nullable OnDrawingChangedListener listener) {
    this.listener = listener;
  }

  public void setDrawingEnabled(boolean enabled) {
    drawingEnabled = enabled;
    currentStroke = null;
    invalidate();
  }

  // Fractions of the grid, with y pointing down.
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

  public void setAreaSize(float areaSizeM) {
    this.areaSizeM = areaSizeM;
    clearTrail();
  }

  // Only for the grid lines, so the grid zooms while the size wheel turns.
  public void setGridSize(float gridSizeM) {
    this.gridSizeM = gridSizeM;
    invalidate();
  }

  public void clearTrail() {
    trail.clear();
    invalidate();
  }

  // Meters right and up from the line's start, heading in radians to the right of up.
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

    corners.reset();
    corners.setFillType(Path.FillType.EVEN_ODD);
    corners.addRect(0f, 0f, width, height, Path.Direction.CW);
    corners.addRoundRect(gridBounds, cornerRadius, cornerRadius, Path.Direction.CW);

    // Stops the back swipe when a line starts at the screen edge.
    Rect grid = new Rect();
    gridBounds.round(grid);
    ViewCompat.setSystemGestureExclusionRects(this, Collections.singletonList(grid));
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
    if (length >= MIN_STROKE_LENGTH) replaceStroke(finished);
  }

  @Override
  public boolean performClick() {
    return super.performClick();
  }

  @Override
  protected void onDraw(Canvas canvas) {
    canvas.drawColor(Color.argb(DIM_ALPHA, 0, 0, 0));
    drawGridLines(canvas);
    canvas.drawPath(corners, whitePaint);
    if (cornerRadius > 0) {
      canvas.drawRoundRect(gridBounds, cornerRadius, cornerRadius, borderPaint);
    }
    if (currentStroke != null) {
      drawLine(canvas, currentStroke, 255);
    } else if (hasStroke()) {
      drawLine(canvas, stroke, trail.isEmpty() ? 255 : PLANNED_LINE_ALPHA);
      drawMarker(canvas, stroke.get(stroke.size() - 1), END_RADIUS_DP, endPaint);
      if (trail.isEmpty()) {
        drawRobot(canvas, stroke.get(0), PathPlanner.startHeading(stroke, areaSizeM));
      } else {
        drawLine(canvas, trail, 255);
        drawRobot(canvas, trail.get(trail.size() - 1), robotHeading);
      }
    }
  }

  private void drawLine(Canvas canvas, List<PathPoint> points, int alpha) {
    Path path = toScreen(points);
    outlinePaint.setAlpha(LINE_OUTLINE_ALPHA * alpha / 255);
    linePaint.setAlpha(alpha);
    canvas.drawPath(path, outlinePaint);
    canvas.drawPath(path, linePaint);
  }

  private void drawMarker(Canvas canvas, PathPoint point, float radiusDp, Paint paint) {
    float x = insideX(point, radiusDp);
    float y = insideY(point, radiusDp);
    canvas.drawCircle(x, y, (radiusDp + MARKER_OUTLINE_DP) * density, whitePaint);
    canvas.drawCircle(x, y, radiusDp * density, paint);
  }

  // The robot, or where it has to start. The arrow shows where it faces.
  private void drawRobot(Canvas canvas, PathPoint point, float heading) {
    drawMarker(canvas, point, ROBOT_RADIUS_DP, robotPaint);
    float x = insideX(point, ROBOT_RADIUS_DP);
    float y = insideY(point, ROBOT_RADIUS_DP);
    drawArrow(canvas, x, y, heading, ARROW_SIZE_DP * density, whitePaint);
  }

  // Keeps a marker at the edge of the grid whole.
  private float insideX(PathPoint point, float radiusDp) {
    float margin = (radiusDp + MARKER_OUTLINE_DP) * density;
    return MathUtils.clamp(screenX(point), gridBounds.left + margin, gridBounds.right - margin);
  }

  private float insideY(PathPoint point, float radiusDp) {
    float margin = (radiusDp + MARKER_OUTLINE_DP) * density;
    return MathUtils.clamp(screenY(point), gridBounds.top + margin, gridBounds.bottom - margin);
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

  // As fractions of the grid. From the middle outwards, so the grid zooms around its middle.
  static float[] getGridLines(float gridSizeM) {
    float cell = GRID_CELL_M / gridSizeM;
    // Without the lines right on the edges.
    int count = (int) (0.5f / cell - 0.01f);
    float[] lines = new float[2 * count + 1];
    for (int i = 0; i < lines.length; i++) {
      lines[i] = 0.5f + (i - count) * cell;
    }
    return lines;
  }

  private void drawGridLines(Canvas canvas) {
    for (float fraction : getGridLines(gridSizeM)) {
      float x = gridBounds.left + fraction * gridBounds.width();
      float y = gridBounds.top + fraction * gridBounds.height();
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
