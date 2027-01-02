package org.openbot.app.robot.drawing;

import android.content.Context;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.util.AttributeSet;
import android.view.Display;
import android.view.View;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.appcompat.widget.AppCompatTextView;
import org.openbot.app.robot.R;

/** Shows the compass direction the phone faces. Keeps its first text if there is no compass. */
public class CompassView extends AppCompatTextView implements SensorEventListener {

  private final SensorManager sensorManager;
  private final String[] directions;
  private final float[] rotationMatrix = new float[9];
  private int shownDegrees = -1;

  public CompassView(@NonNull Context context, @Nullable AttributeSet attrs) {
    super(context, attrs);
    sensorManager = (SensorManager) context.getSystemService(Context.SENSOR_SERVICE);
    directions = getResources().getStringArray(R.array.drawing_directions);
  }

  // Also called when the view is added or removed.
  @Override
  protected void onWindowVisibilityChanged(int visibility) {
    super.onWindowVisibilityChanged(visibility);
    sensorManager.unregisterListener(this);
    if (visibility != View.VISIBLE) return;
    Sensor sensor = sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR);
    if (sensor != null) {
      sensorManager.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI);
    }
  }

  @Override
  public void onSensorChanged(SensorEvent event) {
    Display display = getDisplay();
    if (display == null) return;
    SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values);
    int degrees = Math.round(headingOf(rotationMatrix, display.getRotation())) % 360;
    if (degrees == shownDegrees) return;
    shownDegrees = degrees;
    String direction = directions[Math.round(degrees / 45f) % directions.length];
    setText(getResources().getString(R.string.drawing_direction, degrees, direction));
  }

  @Override
  public void onAccuracyChanged(Sensor sensor, int accuracy) {}

  /**
   * The direction the phone faces, whether it lies flat or stands upright.
   *
   * @param matrix rotation matrix from the phone to the world (east, north, up)
   * @param screenRotation one of the Surface.ROTATION values
   * @return degrees clockwise from north, from 0 to 360
   */
  static float headingOf(float[] matrix, int screenRotation) {
    double angle = Math.toRadians(90 * screenRotation);
    // The top of the screen plus the back camera, so one of them always points ahead.
    double east = Math.sin(angle) * matrix[0] + Math.cos(angle) * matrix[1] - matrix[2];
    double north = Math.sin(angle) * matrix[3] + Math.cos(angle) * matrix[4] - matrix[5];
    return (float) ((Math.toDegrees(Math.atan2(east, north)) + 360) % 360);
  }
}
