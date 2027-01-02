package org.openbot.app.robot.drawing;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** Ready-made drawings, in the order of the drawing_shapes texts after "Custom". */
enum DrawingShape {
  SQUARE(line(0.15f, 0.85f, 0.15f, 0.15f, 0.85f, 0.15f, 0.85f, 0.85f, 0.15f, 0.85f)),
  CIRCLE(circle()),
  TRIANGLE(line(0.15f, 0.85f, 0.5f, 0.15f, 0.85f, 0.85f, 0.15f, 0.85f)),
  L_SHAPE(line(0.8f, 0.85f, 0.2f, 0.85f, 0.2f, 0.15f)),
  ZIGZAG(line(0.25f, 0.85f, 0.75f, 0.675f, 0.25f, 0.5f, 0.75f, 0.325f, 0.25f, 0.15f)),
  S_CURVE(sCurve());

  private static final int CURVE_STEPS = 72;

  /** Fractions of the grid, with y pointing down. */
  final List<PathPoint> stroke;

  DrawingShape(List<PathPoint> stroke) {
    this.stroke = Collections.unmodifiableList(stroke);
  }

  boolean matches(List<PathPoint> other) {
    if (stroke.size() != other.size()) return false;
    for (int i = 0; i < stroke.size(); i++) {
      if (stroke.get(i).x != other.get(i).x || stroke.get(i).y != other.get(i).y) return false;
    }
    return true;
  }

  private static List<PathPoint> line(float... coordinates) {
    List<PathPoint> points = new ArrayList<>();
    for (int i = 0; i + 1 < coordinates.length; i += 2) {
      points.add(new PathPoint(coordinates[i], coordinates[i + 1]));
    }
    return points;
  }

  private static List<PathPoint> circle() {
    List<PathPoint> points = new ArrayList<>();
    for (int i = 0; i <= CURVE_STEPS; i++) {
      double angle = 2 * Math.PI * i / CURVE_STEPS;
      points.add(
          new PathPoint(
              (float) (0.5 - 0.35 * Math.cos(angle)), (float) (0.5 - 0.35 * Math.sin(angle))));
    }
    return points;
  }

  private static List<PathPoint> sCurve() {
    List<PathPoint> points = new ArrayList<>();
    for (int i = 0; i <= CURVE_STEPS; i++) {
      double progress = (double) i / CURVE_STEPS;
      points.add(
          new PathPoint(
              (float) (0.5 - 0.25 * Math.sin(2 * Math.PI * progress)),
              (float) (0.85 - 0.7 * progress)));
    }
    return points;
  }
}
