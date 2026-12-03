//
// Drawing robot: the box the student draws in. It also shows the planned lines and the pen's real path.
//

import UIKit

class DrawingCanvasView: UIView {
    /// Called with the finished stroke, in this view's coordinates.
    var onStrokeFinished: (([CGPoint]) -> Void)?
    /// While locked (the robot is drawing) touches are ignored.
    var isLocked = false

    /// The simplified drawing, in a unit box.
    private(set) var path: [CGPoint] = []
    /// Number of lines already drawn by the robot.
    var completedLines = 0 {
        didSet { setNeedsDisplay() }
    }
    /// The pen's measured path, in the same unit box.
    var trail: [CGPoint] = [] {
        didSet { setNeedsDisplay() }
    }

    private var stroke: [CGPoint] = []
    private let margin: CGFloat = 14

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = UIColor.white.withAlphaComponent(0.92)
        layer.cornerRadius = 10
        clipsToBounds = true
        isMultipleTouchEnabled = false
        contentMode = .redraw
        isAccessibilityElement = true
    }

    func setPath(_ points: [CGPoint]) {
        path = points
        stroke = []
        completedLines = 0
        trail = []
        setNeedsDisplay()
    }

    func clear() {
        setPath([])
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isLocked, let touch = touches.first else {
            return
        }
        path = []
        trail = []
        completedLines = 0
        stroke = [touch.location(in: self)]
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isLocked, !stroke.isEmpty, let touch = touches.first else {
            return
        }
        for t in event?.coalescedTouches(for: touch) ?? [touch] {
            stroke.append(t.location(in: self))
        }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isLocked, !stroke.isEmpty else {
            return
        }
        let finished = stroke
        stroke = []
        onStrokeFinished?(finished)
        setNeedsDisplay()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        stroke = []
        setNeedsDisplay()
    }

    // MARK: - Drawing

    private func toView(_ p: CGPoint) -> CGPoint {
        let side = min(bounds.width, bounds.height) - 2 * margin
        return CGPoint(x: bounds.midX - side / 2 + p.x * side, y: bounds.midY - side / 2 + p.y * side)
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else {
            return
        }
        // Light grid, so the drawing reads as "paper".
        context.setStrokeColor(UIColor.black.withAlphaComponent(0.06).cgColor)
        context.setLineWidth(1)
        let step = bounds.width / 6
        for i in 1..<6 {
            context.move(to: CGPoint(x: CGFloat(i) * step, y: 0))
            context.addLine(to: CGPoint(x: CGFloat(i) * step, y: bounds.height))
            context.move(to: CGPoint(x: 0, y: CGFloat(i) * step))
            context.addLine(to: CGPoint(x: bounds.width, y: CGFloat(i) * step))
        }
        context.strokePath()

        if !stroke.isEmpty {
            strokeLine(stroke, color: .darkGray, width: 3, in: context)
            return
        }
        guard path.count >= 2 else {
            return
        }
        let viewPath = path.map(toView)
        strokeLine(viewPath, color: UIColor.darkGray.withAlphaComponent(0.45), width: 3, in: context)
        if completedLines > 0 {
            strokeLine(Array(viewPath.prefix(completedLines + 1)), color: .systemBlue, width: 3, in: context)
        }
        if trail.count >= 2 {
            strokeLine(trail.map(toView), color: .systemRed, width: 2, in: context)
        }
        for p in viewPath {
            dot(at: p, radius: 3.5, color: .systemBlue, in: context)
        }
        dot(at: viewPath[0], radius: 6, color: .systemGreen, in: context)
        if let pen = trail.last {
            dot(at: toView(pen), radius: 5, color: .systemRed, in: context)
        }
    }

    private func strokeLine(_ points: [CGPoint], color: UIColor, width: CGFloat, in context: CGContext) {
        guard let first = points.first else {
            return
        }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.move(to: first)
        for p in points.dropFirst() {
            context.addLine(to: p)
        }
        context.strokePath()
    }

    private func dot(at p: CGPoint, radius: CGFloat, color: UIColor, in context: CGContext) {
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
    }
}
