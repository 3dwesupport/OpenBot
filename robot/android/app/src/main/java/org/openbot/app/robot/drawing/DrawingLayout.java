package org.openbot.app.robot.drawing;

import android.content.Context;
import android.util.AttributeSet;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import androidx.annotation.Nullable;
import org.openbot.app.robot.R;

// Gives the grid the largest square that leaves room for the controls below or beside it.
public class DrawingLayout extends LinearLayout {

  public DrawingLayout(Context context, @Nullable AttributeSet attrs) {
    super(context, attrs);
  }

  @Override
  protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
    int width = MeasureSpec.getSize(widthMeasureSpec) - getPaddingLeft() - getPaddingRight();
    int height = MeasureSpec.getSize(heightMeasureSpec) - getPaddingTop() - getPaddingBottom();
    View canvas = findViewById(R.id.canvas);
    ViewGroup.LayoutParams params = canvas.getLayoutParams();
    if (getOrientation() == HORIZONTAL) {
      params.height = Math.min(width / 2, height);
    } else {
      // Without the grid first, to know the height of the controls.
      params.height = 0;
      super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED));
      int freeHeight = MeasureSpec.getSize(heightMeasureSpec) - getMeasuredHeight();
      params.height = Math.max(0, Math.min(width, freeHeight));
    }
    params.width = params.height;
    super.onMeasure(widthMeasureSpec, heightMeasureSpec);
  }
}
