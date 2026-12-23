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

    /// In meters, also in between two sizes while the size wheel turns.
    var floorSize: CGFloat = 1 {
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

    /// In meters.
    private static let gridCellSize: CGFloat = 0.5
    private static let gridLineAlpha: CGFloat = 0.35
    /// Darkens the camera image, to see the white line on a bright floor.
    private static let dimAlpha: CGFloat = 0.3
    private static let lineWidth: CGFloat = 6
    private static let lineOutline: CGFloat = 1
    private static let lineOutlineAlpha: CGFloat = 0.35
    /// The line is fainter while the robot drives over it.
    private static let plannedLineAlpha: CGFloat = 0.45
    private static let markerOutline: CGFloat = 4
    private static let endRadius: CGFloat = 6
    private static let robotRadius: CGFloat = 14
    private static let arrowSize: CGFloat = 9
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
        backgroundColor = UIColor.black.withAlphaComponent(DrawingCanvasView.dimAlpha)
        isOpaque = false
        clipsToBounds = true
        isMultipleTouchEnabled = false
        contentMode = .redraw
        isAccessibilityElement = true
        updateBorderColor()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateBorderColor()
    }

    /// Unlike a view, a layer doesn't follow dark mode by itself.
    private func updateBorderColor() {
        layer.borderColor = UIColor.systemGray5.resolvedColor(with: traitCollection).cgColor
    }

    /// As fractions of the grid. From the middle outwards, so the grid zooms around its middle.
    static func gridLines(floorSize: CGFloat) -> [CGFloat] {
        let cell = gridCellSize / floorSize
        // Without the lines right on the edges.
        let count = Int((0.5 / cell - 0.01).rounded(.down))
        return (-count...count).map { 0.5 + CGFloat($0) * cell }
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
            drawLine(currentStroke, in: context)
        } else if let start = stroke.first, let end = stroke.last {
            drawLine(stroke, alpha: robot == nil ? 1 : DrawingCanvasView.plannedLineAlpha, in: context)
            marker(at: end, radius: DrawingCanvasView.endRadius, color: Colors.lightBlack, in: context)
            if let robot = robot {
                drawLine(trail, in: context)
                robotMarker(at: robot.point, heading: robot.heading, in: context)
            } else {
                robotMarker(at: start, heading: startHeading, in: context)
            }
        }
    }

    private func drawGrid(in context: CGContext) {
        context.setStrokeColor(UIColor.white.withAlphaComponent(DrawingCanvasView.gridLineAlpha).cgColor)
        context.setLineWidth(1)
        for fraction in DrawingCanvasView.gridLines(floorSize: floorSize) {
            context.move(to: CGPoint(x: fraction * bounds.width, y: 0))
            context.addLine(to: CGPoint(x: fraction * bounds.width, y: bounds.height))
            context.move(to: CGPoint(x: 0, y: fraction * bounds.height))
            context.addLine(to: CGPoint(x: bounds.width, y: fraction * bounds.height))
        }
        context.strokePath()
    }

    private func drawLine(_ points: [CGPoint], alpha: CGFloat = 1, in context: CGContext) {
        let width = DrawingCanvasView.lineWidth
        strokeLine(points, color: UIColor.black.withAlphaComponent(DrawingCanvasView.lineOutlineAlpha * alpha),
                   width: width + 2 * DrawingCanvasView.lineOutline, in: context)
        strokeLine(points, color: UIColor.white.withAlphaComponent(alpha), width: width, in: context)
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

    private func marker(at point: CGPoint, radius: CGFloat, color: UIColor, in context: CGContext) {
        let p = inside(point, radius: radius)
        for (radius, color) in [(radius + DrawingCanvasView.markerOutline, UIColor.white), (radius, color)] {
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
        }
    }

    /// The robot, or where it has to start. The arrow shows where it faces.
    private func robotMarker(at point: CGPoint, heading: CGFloat, in context: CGContext) {
        let radius = DrawingCanvasView.robotRadius
        marker(at: point, radius: radius, color: Colors.drawingBlue, in: context)
        arrow(at: inside(point, radius: radius), heading: heading, size: DrawingCanvasView.arrowSize, color: .white, in: context)
    }

    /// Keeps a marker at the edge of the grid whole.
    private func inside(_ point: CGPoint, radius: CGFloat) -> CGPoint {
        let p = toView(point)
        let margin = radius + DrawingCanvasView.markerOutline
        return CGPoint(x: max(margin, min(bounds.width - margin, p.x)), y: max(margin, min(bounds.height - margin, p.y)))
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
