package org.openbot.app.robot.drawing;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.os.Bundle;
import android.util.AttributeSet;
import android.util.TypedValue;
import android.view.GestureDetector;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.animation.DecelerateInterpolator;
import android.widget.SeekBar;
import androidx.annotation.Nullable;
import androidx.core.content.ContextCompat;
import androidx.core.graphics.ColorUtils;
import org.openbot.app.robot.R;

/**
 * A ring lying on its side, seen a bit from above, to choose the size of the floor area. Android's
 * own wheels only turn vertically.
 */
public class SizeWheelView extends View {

  public interface OnSizeChangedListener {
    void onSizeChanged();
  }

  private static final int MIN_SIZE_M = 1;
  private static final int MAX_SIZE_M = 3;

  private static final float TEXT_SIZE_SP = 22f;
  private static final float STEP_RAD = (float) Math.toRadians(50);
  private static final int MARKS_PER_STEP = 10;
  // A fraction of the view's width.
  private static final float WHEEL_RADIUS = 0.5f;
  /** How much lower the front of the ring is than its sides. */
  private static final float CURVE_DP = 4f;

  private static final float MARK_LENGTH_DP = 6f;
  private static final float LINE_WIDTH_DP = 1.5f;
  private static final float POINTER_DP = 7f;
  private static final float DISABLED_ALPHA = 0.5f;
  private static final long SNAP_MS = 220;

  private final Paint textPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint linePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint pointerPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Path pointer = new Path();
  private final int textColor;
  private final int selectedColor;
  private final float density;
  private final GestureDetector gestureDetector;

  private int sizeM = MIN_SIZE_M;
  /** The size in the middle of the wheel, in between two sizes while it turns. */
  private float position = MIN_SIZE_M;

  @Nullable private ValueAnimator snapAnimator;
  @Nullable private OnSizeChangedListener listener;

  public SizeWheelView(Context context, @Nullable AttributeSet attrs) {
    super(context, attrs);

    textPaint.setTextAlign(Paint.Align.CENTER);
    textPaint.setFakeBoldText(true);
    density = getResources().getDisplayMetrics().density;
    textColor = ContextCompat.getColor(context, R.color.colorPrimaryDark);
    selectedColor = ContextCompat.getColor(context, R.color.drawing_blue);
    linePaint.setStrokeWidth(LINE_WIDTH_DP * density);
    linePaint.setStrokeCap(Paint.Cap.ROUND);
    linePaint.setColor(textColor);
    pointerPaint.setColor(selectedColor);
    gestureDetector = new GestureDetector(context, new WheelGestureListener());
    gestureDetector.setIsLongpressEnabled(false);
    updateDescription();
  }

  public void setOnSizeChangedListener(@Nullable OnSizeChangedListener listener) {
    this.listener = listener;
  }

  public int getSizeM() {
    return sizeM;
  }

  /** Shows this size at once, without turning the wheel. */
  public void setSizeM(int newSizeM) {
    cancelSnap();
    select(clamp(newSizeM));
    position = sizeM;
    invalidate();
  }

  @Override
  public void setEnabled(boolean enabled) {
    if (enabled == isEnabled()) return;
    super.setEnabled(enabled);
    // The finger may still be on the wheel.
    if (!enabled) turnTo(sizeM);
    invalidate();
  }

  private void select(int newSizeM) {
    if (newSizeM == sizeM) return;
    sizeM = newSizeM;
    updateDescription();
    if (listener != null) listener.onSizeChanged();
  }

  private void selectByUser(int newSizeM) {
    if (newSizeM != sizeM) performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK);
    select(newSizeM);
  }

  /** The size counts at once, the wheel follows. */
  private void turnTo(int newSizeM) {
    cancelSnap();
    selectByUser(newSizeM);
    if (position == sizeM) return;
    snapAnimator = ValueAnimator.ofFloat(position, sizeM);
    snapAnimator.setDuration(SNAP_MS);
    snapAnimator.setInterpolator(new DecelerateInterpolator());
    snapAnimator.addUpdateListener(
        animator -> {
          position = (float) animator.getAnimatedValue();
          invalidate();
        });
    snapAnimator.start();
  }

  private void cancelSnap() {
    if (snapAnimator != null) snapAnimator.cancel();
    snapAnimator = null;
  }

  private static int clamp(int size) {
    return Math.max(MIN_SIZE_M, Math.min(MAX_SIZE_M, size));
  }

  private String getText(int size) {
    return getResources().getString(R.string.drawing_size, size);
  }

  /** Distance between the middle one and its neighbour. */
  private float getSpacing() {
    return WHEEL_RADIUS * getWidth() * (float) Math.sin(STEP_RAD);
  }

  @Override
  protected void onDetachedFromWindow() {
    super.onDetachedFromWindow();
    cancelSnap();
  }

  @Override
  protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
    float pointerSize = POINTER_DP * density;
    pointer.reset();
    pointer.moveTo(width / 2f - pointerSize, 0f);
    pointer.lineTo(width / 2f + pointerSize, 0f);
    pointer.lineTo(width / 2f, pointerSize);
    pointer.close();

    textPaint.setTextSize(
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_SP, TEXT_SIZE_SP, getResources().getDisplayMetrics()));
    // The sizes must not touch, also with a large system font.
    float textWidth = textPaint.measureText(getText(MAX_SIZE_M));
    float maxTextWidth = 0.95f * getSpacing();
    if (textWidth > maxTextWidth) {
      textPaint.setTextSize(textPaint.getTextSize() * maxTextWidth / textWidth);
    }
  }

  @Override
  protected void onDraw(Canvas canvas) {
    super.onDraw(canvas);
    float alpha = isEnabled() ? 1f : DISABLED_ALPHA;
    pointerPaint.setAlpha(Math.round(255 * alpha));
    canvas.drawPath(pointer, pointerPaint);
    drawMarks(canvas, alpha);
    drawSizes(canvas, alpha);
  }

  private float getX(float angle) {
    return getWidth() / 2f + WHEEL_RADIUS * getWidth() * (float) Math.sin(angle);
  }

  /** The upper edge of the ring. The front of the ring is lower than its sides. */
  private float getTop(float facing) {
    return POINTER_DP * density + CURVE_DP * density * facing;
  }

  private float getBottom(float facing) {
    return getHeight() - (CURVE_DP + LINE_WIDTH_DP) * density + CURVE_DP * density * facing;
  }

  /** Marks all around both edges, which show how the ring turns. */
  private void drawMarks(Canvas canvas, float alpha) {
    float markRad = STEP_RAD / MARKS_PER_STEP;
    float turnedRad = position * STEP_RAD;
    int first = (int) Math.ceil((turnedRad - Math.PI / 2) / markRad);
    int last = (int) Math.floor((turnedRad + Math.PI / 2) / markRad);
    for (int i = first; i <= last; i++) {
      float angle = i * markRad - turnedRad;
      float facing = (float) Math.cos(angle);
      float length = MARK_LENGTH_DP * density * (i % MARKS_PER_STEP == 0 ? 1.6f : 1f);
      float x = getX(angle);
      linePaint.setAlpha(Math.round(255 * alpha * (0.1f + 0.5f * facing)));
      canvas.drawLine(x, getTop(facing), x, getTop(facing) + length, linePaint);
      canvas.drawLine(x, getBottom(facing) - length, x, getBottom(facing), linePaint);
    }
  }

  private void drawSizes(Canvas canvas, float alpha) {
    float baseline = -(textPaint.ascent() + textPaint.descent()) / 2;
    for (int size = MIN_SIZE_M; size <= MAX_SIZE_M; size++) {
      float distance = Math.abs(size - position);
      float angle = (size - position) * STEP_RAD;
      // On the back of the ring.
      if (Math.abs(angle) >= Math.PI / 2) continue;
      float facing = (float) Math.cos(angle);

      textPaint.setColor(
          ColorUtils.blendARGB(selectedColor, textColor, Math.min(1f, 2 * distance)));
      textPaint.setAlpha(Math.round(255 * alpha * facing * facing));
      canvas.save();
      canvas.translate(getX(angle), (getTop(facing) + getBottom(facing)) / 2);
      // Text that turns away gets narrower, and smaller as it is further away.
      float scale = 0.3f + 0.7f * facing;
      canvas.scale(facing * scale, scale);
      canvas.drawText(getText(size), 0f, baseline, textPaint);
      canvas.restore();
    }
  }

  // Taps call performClick() from the gesture listener.
  @SuppressWarnings("ClickableViewAccessibility")
  @Override
  public boolean onTouchEvent(MotionEvent event) {
    if (!isEnabled()) return false;
    boolean isHandled = gestureDetector.onTouchEvent(event);
    int action = event.getActionMasked();
    if (action == MotionEvent.ACTION_CANCEL || (action == MotionEvent.ACTION_UP && !isHandled)) {
      turnTo(sizeM);
    }
    return true;
  }

  private class WheelGestureListener extends GestureDetector.SimpleOnGestureListener {
    @Override
    public boolean onDown(MotionEvent event) {
      cancelSnap();
      return true;
    }

    @Override
    public boolean onScroll(MotionEvent down, MotionEvent event, float distanceX, float distanceY) {
      // In landscape the wheel is inside of a scrolling panel.
      if (Math.abs(distanceX) > Math.abs(distanceY)) {
        getParent().requestDisallowInterceptTouchEvent(true);
      }
      float newPosition = position + distanceX / getSpacing();
      position = Math.max(MIN_SIZE_M, Math.min(MAX_SIZE_M, newPosition));
      selectByUser(Math.round(position));
      invalidate();
      return true;
    }

    @Override
    public boolean onFling(MotionEvent down, MotionEvent event, float velocityX, float velocityY) {
      if (Math.abs(velocityX) <= Math.abs(velocityY)) return false;
      // On to the next one in this direction.
      turnTo(clamp((int) (velocityX < 0 ? Math.ceil(position) : Math.floor(position))));
      return true;
    }

    @Override
    public boolean onSingleTapUp(MotionEvent event) {
      performClick();
      int steps = Math.round((event.getX() - getWidth() / 2f) / getSpacing());
      turnTo(clamp(Math.round(position) + steps));
      return true;
    }
  }

  private void updateDescription() {
    setContentDescription(
        getResources().getString(R.string.drawing_grid_size) + ", " + getText(sizeM));
  }

  // Screen readers change the size with the same gesture as on a slider.
  @Override
  public CharSequence getAccessibilityClassName() {
    return SeekBar.class.getName();
  }

  @Override
  public void onInitializeAccessibilityNodeInfo(AccessibilityNodeInfo info) {
    super.onInitializeAccessibilityNodeInfo(info);
    if (!isEnabled()) return;
    if (sizeM < MAX_SIZE_M) {
      info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD);
    }
    if (sizeM > MIN_SIZE_M) {
      info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD);
    }
  }

  @Override
  public boolean performAccessibilityAction(int action, @Nullable Bundle arguments) {
    if (super.performAccessibilityAction(action, arguments)) return true;
    boolean isForward = action == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD;
    if (!isEnabled() || (!isForward && action != AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)) {
      return false;
    }
    int newSize = clamp(sizeM + (isForward ? 1 : -1));
    if (newSize == sizeM) return false;
    turnTo(newSize);
    return true;
  }
}
