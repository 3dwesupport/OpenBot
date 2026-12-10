import UIKit

/// Draws ROIs, image centre, the followed line (start to end), corner and status.
final class LineOverlayView: UIView {
    private static let pad: CGFloat = 6
    private static let radius: CGFloat = 6
    private static let font = UIFont.systemFont(ofSize: 14)
    private static let cornerColor = UIColor(red: 1, green: 140.0 / 255.0, blue: 0, alpha: 1)

    private var result: LineTrackingResult?
    private var mapper: PreviewMapper?
    private var roiTop: [Int] = []
    private var roiBottom: [Int] = []
    private var imageWidth = 0
    private var status = ""
    private var statusColor = UIColor.gray
    /// Keeps the status clear of the navigation bar and notch.
    var statusInsets = UIEdgeInsets.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Call on the main thread.
    func update(result: LineTrackingResult, mapper: PreviewMapper?, imageWidth: Int, roiTop: [Int], roiBottom: [Int],
                status: String, statusColor: UIColor) {
        self.result = result
        self.mapper = mapper
        self.imageWidth = imageWidth
        self.roiTop = roiTop
        self.roiBottom = roiBottom
        self.status = status
        self.statusColor = statusColor
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if let mapper = mapper, !roiTop.isEmpty {
            drawRois(context, mapper)
            drawCentre(context, mapper)
            drawLine(context, mapper)
        }
        drawStatus()
    }

    private func point(_ mapper: PreviewMapper, _ x: Float, _ y: Float) -> CGPoint {
        let p = mapper.imageToView(x, y)
        return CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
    }

    private func drawRois(_ context: CGContext, _ mapper: PreviewMapper) {
        context.setLineWidth(1.5)
        context.setStrokeColor(UIColor(white: 1, alpha: 200.0 / 255.0).cgColor)
        for i in 0..<roiTop.count {
            let a = point(mapper, 0, Float(roiTop[i]))
            let b = point(mapper, Float(imageWidth - 1), Float(roiBottom[i]))
            context.stroke(CGRect(x: min(a.x, b.x), y: a.y, width: abs(b.x - a.x), height: b.y - a.y))
        }
    }

    private func drawCentre(_ context: CGContext, _ mapper: PreviewMapper) {
        let centre = Float(imageWidth - 1) / 2
        let top = point(mapper, centre, Float(roiTop[roiTop.count - 1]))
        let bottom = point(mapper, centre, Float(roiBottom[0]))
        context.setLineWidth(1.5)
        context.setStrokeColor(UIColor.yellow.cgColor)
        context.setLineDash(phase: 0, lengths: [8, 6])
        context.move(to: top)
        context.addLine(to: bottom)
        context.strokePath()
        context.setLineDash(phase: 0, lengths: [])
    }

    private func drawLine(_ context: CGContext, _ mapper: PreviewMapper) {
        guard let result = result, result.detected else { return }
        let path = UIBezierPath()
        var started = false
        UIColor.green.setFill()
        for i in 0..<result.centroidX.count where result.roiFound[i] {
            let p = point(mapper, result.centroidX[i], result.centroidY[i])
            dot(p, LineOverlayView.radius)
            if started { path.addLine(to: p) } else { path.move(to: p) }
            started = true
        }
        // The line goes on to its end point (ring); a corner shows as an orange dot.
        if started && !result.endX.isNaN {
            drawEnd(path, result, mapper)
        }
        UIColor.green.setStroke()
        path.lineWidth = 3
        path.stroke()
    }

    private func drawEnd(_ path: UIBezierPath, _ result: LineTrackingResult, _ mapper: PreviewMapper) {
        var corner: CGPoint?
        if result.hasCorner {
            let c = point(mapper, result.cornerX, result.cornerY)
            path.addLine(to: c)
            corner = c
        }
        let end = point(mapper, result.endX, result.endY)
        path.addLine(to: end)
        let ring = UIBezierPath(ovalIn: CGRect(x: end.x - LineOverlayView.radius, y: end.y - LineOverlayView.radius,
                                               width: LineOverlayView.radius * 2, height: LineOverlayView.radius * 2))
        ring.lineWidth = 3
        UIColor.green.setStroke()
        ring.stroke()
        if let corner = corner {
            LineOverlayView.cornerColor.setFill()
            dot(corner, LineOverlayView.radius * 1.3)
        }
    }

    private func dot(_ center: CGPoint, _ radius: CGFloat) {
        UIBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
    }

    private func drawStatus() {
        if status.isEmpty { return }
        let pad = LineOverlayView.pad
        let attributes: [NSAttributedString.Key: Any] = [.font: LineOverlayView.font, .foregroundColor: UIColor.white]
        let size = (status as NSString).size(withAttributes: attributes)
        let chip = CGRect(x: statusInsets.left + pad, y: statusInsets.top + pad, width: size.width + 2 * pad, height: size.height + 2 * pad)
        statusColor.setFill()
        UIBezierPath(roundedRect: chip, cornerRadius: pad).fill()
        (status as NSString).draw(at: CGPoint(x: chip.minX + pad, y: chip.minY + pad), withAttributes: attributes)
    }
}
