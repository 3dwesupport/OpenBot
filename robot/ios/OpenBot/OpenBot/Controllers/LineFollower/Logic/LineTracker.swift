import Foundation

/// Picks the line blob per ROI and measures the line.
final class LineTracker {
    /// Largest sideways jump, as a share of the image width.
    static let maxJumpFraction = 0.3
    /// How long the last line position is remembered.
    static let memoryMs: Int64 = 300
    /// Corner must sit this share of the image width off the chord.
    static let cornerMinOffset = 0.05
    /// Bends at or above this many degrees count as a corner.
    static let cornerMinDeg = 60.0
    /// Blobs thinner than this share of the tape width are seams.
    static let thinShare = 0.4
    /// Blobs smaller than this share of the tape area are specks.
    static let speckShare = 0.25
    /// Line this far (px) past a bend on the straight way: a crossing.
    static let crossingCheckPx = 12
    /// At a T-junction the robot turns this way (degrees).
    static let junctionTurnDeg = -90.0
    /// Weight of the old tape width and area per frame.
    static let widthSmoothing = 0.8

    private static let roiWeights = [0.5, 0.3, 0.2]
    private static let n = LineCandidates.roiCount

    private var lastX = [Float](repeating: .nan, count: n)
    // Tape width per zone, kept across resets; NaN until learned.
    private var lineWidth = [Float](repeating: .nan, count: n)
    // Tape area per zone; NaN until learned.
    private var lineArea = [Float](repeating: .nan, count: n)
    private var lastSeenMs: Int64 = 0
    private var hasLast = false
    // The last bend checked was a crossing.
    private var crossing = false
    // Where the line meets the bar of a T-junction, in image pixels.
    private var junction: (x: Float, y: Float) = (0, 0)

    init() {
        reset()
    }

    func reset() {
        lastX = [Float](repeating: .nan, count: LineTracker.n)
        hasLast = false
    }

    /// Starts at the blob closest to the robot; upper zones use only its line.
    func update(_ c: LineCandidates, path: LinePath? = nil, mapper: BirdsEyeMapper,
                timestampMs: Int64) -> LineTrackingResult {
        let n = LineTracker.n
        let memory = hasLast && timestampMs - lastSeenMs <= LineTracker.memoryMs
        let maxJump = Float(LineTracker.maxJumpFraction * Double(c.imageWidth))
        var found = [Bool](repeating: false, count: n)
        var startWidth: Float = 0
        var xs = [Float](repeating: .nan, count: n)
        var ys = [Float](repeating: .nan, count: n)

        for i in 0..<n {
            let expected: Float
            let hasReference: Bool
            if i > 0 && found[i - 1] {
                let slope: Float = i > 1 && found[i - 2] ? xs[i - 1] - xs[i - 2] : 0
                expected = xs[i - 1] + slope
                hasReference = true
            } else if memory && !lastX[i].isNaN {
                expected = lastX[i]
                hasReference = true
            } else {
                expected = Float(c.imageWidth) / 2
                hasReference = false
            }
            let line = (path?.isTraced ?? false) ? path : nil
            let best = nearest(c, roi: i, expected: expected, line: line,
                               tapeWidth: lineWidth[i], tapeArea: lineArea[i])
            if best < 0 { continue }
            // Same connected line: no jump limit.
            if line == nil && hasReference && abs(c.x[i][best] - expected) > maxJump { continue }
            found[i] = true
            xs[i] = c.x[i][best]
            ys[i] = c.y[i][best]
            lineWidth[i] = LineTracker.learn(lineWidth[i], c.width[i][best])
            lineArea[i] = LineTracker.learn(lineArea[i], c.area[i][best])
            if let path = path, line == nil {
                path.trace(c.seedX[i][best], c.seedY[i][best], startX: xs[i], startY: ys[i])
                startWidth = c.width[i][best]
            }
        }

        let detected = found[0] || found[1]
        if detected {
            lastX = xs
            lastSeenMs = timestampMs
            hasLast = true
        }

        var positionPct = 0.0
        var confidence = 0.0
        for i in 0..<n where found[i] {
            confidence += LineTracker.roiWeights[i]
        }
        for i in 0..<n where found[i] {
            let half = Double(c.imageWidth) / 2.0
            positionPct = LineMath.clamp((Double(xs[i]) - Double(c.imageWidth - 1) / 2.0) / half * 100, -100, 100)
            break
        }
        var angleDeg = 0.0
        var curveDeg = Double.nan
        var endX = Float.nan
        var endY = Float.nan
        var turnDeg = Double.nan
        var endPct = Double.nan
        var cornerX = Float.nan
        var cornerY = Float.nan
        if detected {
            let pts = groundPoints(found, xs, ys, mapper)
            angleDeg = LineTracker.fitAngle(pts)
            if let p0 = pts[0], let p1 = pts[1], let p2 = pts[2] {
                curveDeg = LineTracker.segmentAngle(p1, p2) - LineTracker.segmentAngle(p0, p1)
            }
            if let path = path, path.isTraced {
                endX = path.endX
                endY = path.endY
                if isJunction(path, found, xs, ys, startWidth) {
                    crossing = false
                    turnDeg = LineTracker.junctionTurnDeg
                    cornerX = junction.x
                    cornerY = junction.y
                    endPct = LineMath.signum(LineTracker.junctionTurnDeg) * 100
                } else {
                    turnDeg = cornerTurn(c, path, startWidth, found, xs, ys, mapper)
                    cornerX = path.cornerX
                    cornerY = path.cornerY
                    // At a crossing the end point may be on a side arm, so skip its side.
                    if !crossing {
                        endPct = LineMath.clamp(
                            (Double(endX) - Double(c.imageWidth - 1) / 2.0) / (Double(c.imageWidth) / 2.0) * 100,
                            -100, 100)
                    }
                }
                // A corner ahead sets the bend, so the robot brakes early.
                if !turnDeg.isNaN { curveDeg = LineMath.clamp(turnDeg, -90, 90) }
            }
        } else {
            confidence = 0
        }
        let corner = !turnDeg.isNaN
        return LineTrackingResult(
            detected: detected,
            roiFound: found,
            centroidX: xs,
            centroidY: ys,
            positionPct: positionPct,
            angleDeg: angleDeg,
            curveDeg: curveDeg,
            confidence: confidence,
            timestampMs: timestampMs,
            endX: endX,
            endY: endY,
            cornerX: corner ? cornerX : .nan,
            cornerY: corner ? cornerY : .nan,
            cornerTurnDeg: turnDeg,
            cornerRowPct: corner ? Double(cornerY) / Double(c.imageHeight) : .nan,
            endPositionPct: endPct)
    }

    // Turn (degrees, + right) from start->corner to corner->end; NaN if none.
    private func cornerTurn(_ c: LineCandidates, _ path: LinePath, _ startWidth: Float,
                            _ found: [Bool], _ xs: [Float], _ ys: [Float],
                            _ mapper: BirdsEyeMapper) -> Double {
        crossing = false
        // Wide lines need a bigger offset, so their width is no corner.
        let minPx = Swift.max(LineTracker.cornerMinOffset * Double(c.imageWidth), Double(startWidth))
        if path.cornerOffset < minPx { return .nan }
        let first = found[0] ? 0 : 1
        crossing = LineTracker.goesStraightOn(path, xs[first], ys[first], startWidth)
        if crossing { return .nan }
        guard let start = mapper.toGround(Double(xs[first]), Double(ys[first])),
              let corner = mapper.toGround(Double(path.cornerX), Double(path.cornerY)),
              let end = mapper.toGround(Double(path.endX), Double(path.endY)) else {
            return .nan
        }
        var turn = LineTracker.segmentAngle(corner, end) - LineTracker.segmentAngle(start, corner)
        turn = (turn + 540).truncatingRemainder(dividingBy: 360) - 180
        return abs(turn) >= LineTracker.cornerMinDeg ? turn : .nan
    }

    // T-junction: the line ends in a bar going left and right.
    private func isJunction(_ path: LinePath, _ found: [Bool], _ xs: [Float], _ ys: [Float],
                            _ width: Float) -> Bool {
        let first = found[0] ? 0 : 1
        if first + 1 >= LineTracker.n || !found[first + 1] || width <= 0 { return false }
        var dx = Double(xs[first + 1] - xs[first])
        var dy = Double(ys[first + 1] - ys[first])
        let len = hypot(dx, dy)
        if len < 1 { return false }
        dx /= len
        dy /= len
        // Walk up the line to where it ends (far edge of the bar).
        var steps = 0
        while steps < 1000
            && path.contains(LineMath.round(Double(xs[first]) + dx * Double(steps + 1)),
                             LineMath.round(Double(ys[first]) + dy * Double(steps + 1))) {
            steps += 1
        }
        let bx = Double(xs[first]) + dx * (Double(steps) - Double(width) / 2.0)
        let by = Double(ys[first]) + dy * (Double(steps) - Double(width) / 2.0)
        for side in stride(from: -1, through: 1, by: 2) {
            for k in 1...3 {
                let d = Double(side) * (Double(width) + Double(LineTracker.crossingCheckPx * k) / 3.0)
                if !path.contains(LineMath.round(bx - dy * d), LineMath.round(by + dx * d)) {
                    return false
                }
            }
        }
        junction = (Float(bx), Float(by))
        return true
    }

    // True when the line also goes straight on past the bend (crossing).
    private static func goesStraightOn(_ path: LinePath, _ startX: Float, _ startY: Float,
                                       _ width: Float) -> Bool {
        let dx = Double(path.cornerX - startX)
        let dy = Double(path.cornerY - startY)
        let len = hypot(dx, dy)
        if len < 1 { return false }
        for k in 1...3 {
            let d = len + Double(width) + Double(crossingCheckPx * k) / 3.0
            let x = LineMath.round(Double(startX) + dx / len * d)
            let y = LineMath.round(Double(startY) + dy / len * d)
            if !path.contains(x, y) { return false }
        }
        return true
    }

    // Smoothed tape size; much bigger values (corner) are skipped.
    private static func learn(_ known: Float, _ value: Float) -> Float {
        if known.isNaN { return value }
        if value > 2 * known { return known }
        return Float(widthSmoothing * Double(known) + (1 - widthSmoothing) * Double(value))
    }

    private func nearest(_ c: LineCandidates, roi: Int, expected: Float, line: LinePath?,
                         tapeWidth: Float, tapeArea: Float) -> Int {
        var best = -1
        var bestDistance = Float.greatestFiniteMagnitude
        for k in 0..<c.count[roi] {
            if !tapeWidth.isNaN && Double(c.width[roi][k]) < LineTracker.thinShare * Double(tapeWidth) { continue }
            if !tapeArea.isNaN && Double(c.area[roi][k]) < LineTracker.speckShare * Double(tapeArea) { continue }
            if let line = line, !line.contains(c.seedX[roi][k], c.seedY[roi][k]) { continue }
            let d = abs(c.x[roi][k] - expected)
            if d < bestDistance {
                bestDistance = d
                best = k
            }
        }
        return best
    }

    private func groundPoints(_ found: [Bool], _ xs: [Float], _ ys: [Float],
                              _ mapper: BirdsEyeMapper) -> [GroundPoint?] {
        (0..<LineTracker.n).map { i in
            found[i] ? mapper.toGround(Double(xs[i]), Double(ys[i])) : nil
        }
    }

    /// Least-squares fit of lateral = a + b * forward; returns atan(b) in degrees.
    static func fitAngle(_ pts: [GroundPoint?]) -> Double {
        var n = 0
        var sz = 0.0, sx = 0.0, szz = 0.0, szx = 0.0
        for case let p? in pts {
            n += 1
            sz += p.forward
            sx += p.lateral
            szz += p.forward * p.forward
            szx += p.forward * p.lateral
        }
        if n < 2 { return 0 }
        let denominator = Double(n) * szz - sz * sz
        if abs(denominator) < 1e-9 { return 0 }
        let slope = (Double(n) * szx - sz * sx) / denominator
        return LineMath.toDegrees(atan(slope))
    }

    private static func segmentAngle(_ near: GroundPoint, _ far: GroundPoint) -> Double {
        LineMath.toDegrees(atan2(far.lateral - near.lateral, far.forward - near.forward))
    }
}
