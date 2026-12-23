//
// Draw & Drive: a square grid the user draws a single line on. It stands for a real floor area.
// It is see-through, with the live camera image behind it, and also shows the robot and the path it really took.
//

import UIKit

class DrawingCanvasView: UIView {
    /// Called when the line was drawn, undone, redone or cleared.
    var onDrawingChanged: (() -> Void)?
    /// While locked (the robot is drawing) touches are ignored.
    var isLocked = false {
        didSet {
            currentStroke = []
            setNeedsDisplay()
        }
    }

    /// Where the robot has to face at the start of the line, in radians to the right of "up".
    var startHeading: CGFloat = 0 {
        didSet { setNeedsDisplay() }
    }

    /// The line in drawing order, as fractions of the grid with y pointing down. Empty until the user has drawn.
    private(set) var stroke: [CGPoint] = []
    private var undoStates: [[CGPoint]] = []
    private var redoStates: [[CGPoint]] = []
    private var currentStroke: [CGPoint] = []

    /// Where the robot has been, as fractions of the grid.
    private var trail: [CGPoint] = []
    private var robot: (point: CGPoint, heading: CGFloat)?

    private static let gridCells = 8
    static let cornerRadius: CGFloat = 12
    private static let gridLineAlpha: CGFloat = 0.55
    private static let lineWidth: CGFloat = 4
    /// White around the line and the dots, to see them on any camera image.
    private static let outline: CGFloat = 2
    private static let dotRadius: CGFloat = 7
    private static let robotSize: CGFloat = 12
    /// Shorter strokes, as fractions of the grid, are accidental touches.
    private static let minStrokeLength: CGFloat = 0.03
    /// The trail only gets points that moved this far, so it stays short.
    private static let minTrailStep: CGFloat = 0.005

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = .clear
        isOpaque = false
        layer.cornerRadius = DrawingCanvasView.cornerRadius
        layer.borderWidth = 2
        layer.borderColor = Colors.drawingGrid.cgColor
        clipsToBounds = true
        isMultipleTouchEnabled = false
        contentMode = .redraw
        isAccessibilityElement = true
    }

    // MARK: - The line and its history

    var canUndo: Bool { !undoStates.isEmpty }
    var canRedo: Bool { !redoStates.isEmpty }

    func undo() {
        guard let previous = undoStates.popLast() else {
            return
        }
        redoStates.append(stroke)
        stroke = previous
        changed()
    }

    func redo() {
        guard let next = redoStates.popLast() else {
            return
        }
        undoStates.append(stroke)
        stroke = next
        changed()
    }

    func clear() {
        if !stroke.isEmpty {
            replaceStroke([])
        }
    }

    /// Replaces the line with a new one, unless that is only an accidental touch.
    func finishStroke(_ points: [CGPoint]) {
        let length = zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        if length >= DrawingCanvasView.minStrokeLength {
            replaceStroke(points)
        }
    }

    private func replaceStroke(_ points: [CGPoint]) {
        undoStates.append(stroke)
        redoStates = []
        stroke = points
        changed()
    }

    private func changed() {
        clearTrail()
        onDrawingChanged?()
    }

    // MARK: - The robot

    /// Shows where the robot is, and leaves a trail behind it. `heading` is in radians to the right of "up".
    func setRobot(at point: CGPoint, heading: CGFloat) {
        robot = (point, heading)
        if trail.last.map({ hypot(point.x - $0.x, point.y - $0.y) >= DrawingCanvasView.minTrailStep }) ?? true {
            trail.append(point)
        }
        setNeedsDisplay()
    }

    func clearTrail() {
        trail = []
        robot = nil
        setNeedsDisplay()
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isLocked, let touch = touches.first else {
            return
        }
        currentStroke = [toFraction(touch.location(in: self))]
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isLocked, !currentStroke.isEmpty, let touch = touches.first else {
            return
        }
        for t in event?.coalescedTouches(for: touch) ?? [touch] {
            currentStroke.append(toFraction(t.location(in: self)))
        }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isLocked, !currentStroke.isEmpty else {
            return
        }
        let finished = currentStroke
        currentStroke = []
        finishStroke(finished)
        setNeedsDisplay()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        currentStroke = []
        setNeedsDisplay()
    }

    // MARK: - Drawing

    private func toFraction(_ p: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(1, p.x / max(1, bounds.width))), y: max(0, min(1, p.y / max(1, bounds.height))))
    }

    private func toView(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * bounds.width, y: p.y * bounds.height)
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else {
            return
        }
        drawGrid(in: context)
        if !currentStroke.isEmpty {
            outlinedLine(currentStroke, in: context)
        } else if let start = stroke.first, let end = stroke.last {
            outlinedLine(stroke, in: context)
            dot(at: toView(end), color: Colors.drawingEnd, in: context)
            dot(at: toView(start), color: Colors.drawingStart, in: context)
            if robot == nil {
                // The direction the robot has to face. It is on top of the line, so it needs an outline too.
                let radius = DrawingCanvasView.dotRadius
                let start = toView(start)
                let tip = CGPoint(x: start.x + 3 * radius * sin(startHeading), y: start.y - 3 * radius * cos(startHeading))
                arrow(at: tip, heading: startHeading, size: 1.6 * radius, color: .white, in: context)
                arrow(at: tip, heading: startHeading, size: radius, color: Colors.drawingStart, in: context)
            }
        }
        if let robot = robot {
            strokeLine(trail, color: Colors.drawingTrail, width: DrawingCanvasView.lineWidth / 2, in: context)
            arrow(at: toView(robot.point), heading: robot.heading, size: DrawingCanvasView.robotSize, color: Colors.drawingArrow, in: context)
        }
    }

    private func drawGrid(in context: CGContext) {
        context.setStrokeColor(UIColor.white.withAlphaComponent(DrawingCanvasView.gridLineAlpha).cgColor)
        context.setLineWidth(1)
        for i in 1..<DrawingCanvasView.gridCells {
            let fraction = CGFloat(i) / CGFloat(DrawingCanvasView.gridCells)
            context.move(to: CGPoint(x: fraction * bounds.width, y: 0))
            context.addLine(to: CGPoint(x: fraction * bounds.width, y: bounds.height))
            context.move(to: CGPoint(x: 0, y: fraction * bounds.height))
            context.addLine(to: CGPoint(x: bounds.width, y: fraction * bounds.height))
        }
        context.strokePath()
    }

    private func outlinedLine(_ points: [CGPoint], in context: CGContext) {
        let width = DrawingCanvasView.lineWidth
        strokeLine(points, color: .white, width: width + 2 * DrawingCanvasView.outline, in: context)
        strokeLine(points, color: Colors.drawingBlue, width: width, in: context)
    }

    private func strokeLine(_ points: [CGPoint], color: UIColor, width: CGFloat, in context: CGContext) {
        guard points.count >= 2 else {
            return
        }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addLines(between: points.map(toView))
        context.strokePath()
    }

    private func dot(at p: CGPoint, color: UIColor, in context: CGContext) {
        let radius = DrawingCanvasView.dotRadius
        for (radius, color) in [(radius + DrawingCanvasView.outline, UIColor.white), (radius, color)] {
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
        }
    }

    private func arrow(at p: CGPoint, heading: CGFloat, size: CGFloat, color: UIColor, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: p.x, y: p.y)
        context.rotate(by: heading)
        context.setFillColor(color.cgColor)
        context.addLines(between: [
            CGPoint(x: 0, y: -size), CGPoint(x: 0.7 * size, y: 0.8 * size),
            CGPoint(x: 0, y: 0.4 * size), CGPoint(x: -0.7 * size, y: 0.8 * size),
        ])
        context.fillPath()
        context.restoreGState()
    }
}
