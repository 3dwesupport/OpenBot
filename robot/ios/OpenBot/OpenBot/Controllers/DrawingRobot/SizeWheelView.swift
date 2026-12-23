//
// Draw & Drive: a ring lying on its side, seen a bit from above, to choose the size of the floor area.
// It looks and works like SizeWheelView in the Android app.
//

import UIKit

class SizeWheelView: UIView, UIGestureRecognizerDelegate {
    static let sizes = 1...5

    /// Called when the user has chosen another size.
    var onSizeChanged: (() -> Void)?
    /// Called for every step while the wheel turns.
    var onTurned: (() -> Void)?

    /// In meters.
    private(set) var size = SizeWheelView.sizes.lowerBound
    /// The size in the middle of the wheel, in between two sizes while it turns.
    private(set) var position = CGFloat(SizeWheelView.sizes.lowerBound) {
        didSet { onTurned?() }
    }

    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else {
                return
            }
            // This also ends a drag, and then the wheel turns to the nearest size.
            gestureRecognizers?.forEach { $0.isEnabled = isEnabled }
            updateAccessibility()
            setNeedsDisplay()
        }
    }

    private static let fontSize: CGFloat = 22
    private static let stepAngle: CGFloat = 50 * .pi / 180
    private static let marksPerStep = 10
    /// A fraction of the view's width.
    private static let wheelRadius: CGFloat = 0.5
    /// How much lower the front of the ring is than its sides.
    private static let curve: CGFloat = 4
    private static let markLength: CGFloat = 6
    private static let lineWidth: CGFloat = 1.5
    private static let pointerSize: CGFloat = 7
    private static let disabledAlpha: CGFloat = 0.5
    private static let snapDuration: CFTimeInterval = 0.22
    /// Points per second. A slower drag turns to the nearest size.
    private static let minFlingSpeed: CGFloat = 200

    private var snapLink: CADisplayLink?
    private var snapFrom: CGFloat = 0
    private var snapStart: CFTimeInterval = 0
    private var dragStart: CGFloat = 0
    private let haptics = UISelectionFeedbackGenerator()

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
        contentMode = .redraw
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        pan.delegate = self
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityLabel = Strings.drawingRobotFloorSize
        updateAccessibility()
    }

    override var intrinsicContentSize: CGSize { CGSize(width: 160, height: 53) }

    /// Shows this size at once, without turning the wheel.
    func setSize(_ newSize: Int) {
        stopSnap()
        size = SizeWheelView.clamp(newSize)
        position = CGFloat(size)
        updateAccessibility()
        setNeedsDisplay()
    }

    private func select(_ newSize: Int) {
        guard newSize != size else {
            return
        }
        size = newSize
        haptics.selectionChanged()
        updateAccessibility()
        onSizeChanged?()
    }

    private static func clamp(_ size: Int) -> Int {
        max(sizes.lowerBound, min(sizes.upperBound, size))
    }

    private static func text(_ size: Int) -> String {
        String(format: Strings.drawingRobotSize, size)
    }

    /// Distance between the middle one and its neighbour.
    private var spacing: CGFloat {
        max(1, SizeWheelView.wheelRadius * bounds.width * sin(SizeWheelView.stepAngle))
    }

    // MARK: - Turning

    /// The size counts at once, the wheel follows.
    private func turn(to newSize: Int) {
        stopSnap()
        select(newSize)
        guard position != CGFloat(size) else {
            return
        }
        snapFrom = position
        snapStart = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(snapStep))
        link.add(to: .main, forMode: .common)
        snapLink = link
    }

    @objc private func snapStep() {
        let t = CGFloat(min(1, max(0, (CACurrentMediaTime() - snapStart) / SizeWheelView.snapDuration)))
        position = snapFrom + (CGFloat(size) - snapFrom) * (1 - (1 - t) * (1 - t))
        if t == 1 {
            stopSnap()
        }
        setNeedsDisplay()
    }

    private func stopSnap() {
        snapLink?.invalidate()
        snapLink = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            setSize(size)
        }
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            stopSnap()
            dragStart = position
        case .changed:
            let newPosition = dragStart - pan.translation(in: self).x / spacing
            position = max(CGFloat(SizeWheelView.sizes.lowerBound), min(CGFloat(SizeWheelView.sizes.upperBound), newPosition))
            select(Int(position.rounded()))
            setNeedsDisplay()
        case .ended:
            let speed = pan.velocity(in: self).x
            if abs(speed) < SizeWheelView.minFlingSpeed {
                turn(to: size)
            } else {
                // On to the next one in this direction.
                turn(to: SizeWheelView.clamp(Int(position.rounded(speed < 0 ? .up : .down))))
            }
        default:
            turn(to: size)
        }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let steps = Int(((tap.location(in: self).x - bounds.midX) / spacing).rounded())
        turn(to: SizeWheelView.clamp(Int(position.rounded()) + steps))
    }

    /// In landscape the wheel is inside of a scrolling panel, which needs the vertical drags.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    // MARK: - Drawing

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else {
            return
        }
        let alpha = isEnabled ? 1 : SizeWheelView.disabledAlpha
        drawPointer(in: context, alpha: alpha)
        drawMarks(in: context, alpha: alpha)
        drawSizes(in: context, alpha: alpha)
    }

    private func x(at angle: CGFloat) -> CGFloat {
        bounds.midX + SizeWheelView.wheelRadius * bounds.width * sin(angle)
    }

    /// The upper edge of the ring. The front of the ring is lower than its sides.
    private func top(facing: CGFloat) -> CGFloat {
        SizeWheelView.pointerSize + SizeWheelView.curve * facing
    }

    private func bottom(facing: CGFloat) -> CGFloat {
        bounds.height - SizeWheelView.curve - SizeWheelView.lineWidth + SizeWheelView.curve * facing
    }

    private func drawPointer(in context: CGContext, alpha: CGFloat) {
        let size = SizeWheelView.pointerSize
        context.setFillColor(Colors.drawingBlue.withAlphaComponent(alpha).cgColor)
        context.addLines(between: [
            CGPoint(x: bounds.midX - size, y: 0), CGPoint(x: bounds.midX + size, y: 0), CGPoint(x: bounds.midX, y: size),
        ])
        context.fillPath()
    }

    /// Marks all around both edges, which show how the ring turns.
    private func drawMarks(in context: CGContext, alpha: CGFloat) {
        let markAngle = SizeWheelView.stepAngle / CGFloat(SizeWheelView.marksPerStep)
        let turned = position * SizeWheelView.stepAngle
        let first = Int(((turned - .pi / 2) / markAngle).rounded(.up)), last = Int(((turned + .pi / 2) / markAngle).rounded(.down))
        context.setLineWidth(SizeWheelView.lineWidth)
        context.setLineCap(.round)
        for i in first...last {
            let angle = CGFloat(i) * markAngle - turned
            let facing = cos(angle)
            let length = SizeWheelView.markLength * (i % SizeWheelView.marksPerStep == 0 ? 1.6 : 1)
            let x = x(at: angle), top = top(facing: facing), bottom = bottom(facing: facing)
            context.setStrokeColor(Colors.drawingText.withAlphaComponent(alpha * (0.1 + 0.5 * facing)).cgColor)
            context.move(to: CGPoint(x: x, y: top))
            context.addLine(to: CGPoint(x: x, y: top + length))
            context.move(to: CGPoint(x: x, y: bottom - length))
            context.addLine(to: CGPoint(x: x, y: bottom))
            context.strokePath()
        }
    }

    private func drawSizes(in context: CGContext, alpha: CGFloat) {
        let font = fittingFont()
        for size in SizeWheelView.sizes {
            let distance = CGFloat(size) - position
            let angle = distance * SizeWheelView.stepAngle
            // On the back of the ring.
            guard abs(angle) < .pi / 2 else {
                continue
            }
            let facing = cos(angle)
            let color = SizeWheelView.blend(Colors.drawingBlue, Colors.drawingText, min(1, 2 * abs(distance)))
            let text = NSAttributedString(string: SizeWheelView.text(size), attributes: [
                .font: font, .foregroundColor: color.withAlphaComponent(alpha * facing * facing),
            ])
            let textSize = text.size()
            context.saveGState()
            context.translateBy(x: x(at: angle), y: (top(facing: facing) + bottom(facing: facing)) / 2)
            // Text that turns away gets narrower, and smaller as it is further away.
            let scale = 0.3 + 0.7 * facing
            context.scaleBy(x: facing * scale, y: scale)
            text.draw(at: CGPoint(x: -textSize.width / 2, y: -textSize.height / 2))
            context.restoreGState()
        }
    }

    /// The sizes must not touch.
    private func fittingFont() -> UIFont {
        let font = UIFont.boldSystemFont(ofSize: SizeWheelView.fontSize)
        let width = NSAttributedString(string: SizeWheelView.text(SizeWheelView.sizes.upperBound), attributes: [.font: font]).size().width
        let maxWidth = 0.95 * spacing
        return width > maxWidth ? font.withSize(SizeWheelView.fontSize * maxWidth / width) : font
    }

    private static func blend(_ from: UIColor, _ to: UIColor, _ t: CGFloat) -> UIColor {
        var a: (CGFloat, CGFloat, CGFloat) = (0, 0, 0), b: (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        from.getRed(&a.0, green: &a.1, blue: &a.2, alpha: nil)
        to.getRed(&b.0, green: &b.1, blue: &b.2, alpha: nil)
        return UIColor(red: a.0 + t * (b.0 - a.0), green: a.1 + t * (b.1 - a.1), blue: a.2 + t * (b.2 - a.2), alpha: 1)
    }

    // MARK: - VoiceOver

    private func updateAccessibility() {
        accessibilityValue = SizeWheelView.text(size)
        accessibilityTraits = isEnabled ? .adjustable : [.adjustable, .notEnabled]
    }

    override func accessibilityIncrement() {
        if isEnabled {
            turn(to: SizeWheelView.clamp(size + 1))
        }
    }

    override func accessibilityDecrement() {
        if isEnabled {
            turn(to: SizeWheelView.clamp(size - 1))
        }
    }
}
