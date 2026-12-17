import Foundation

/// Turns line position and angle into left/right wheel speeds (-1 to 1).
final class LineSteering {
    /// At 60 degrees or more the base speed drops by this share.
    static let curveSlowdown = 0.6
    static let curveFullDeg = 60.0
    /// Bends below this count as straight.
    static let curveStartDeg = 10.0
    /// At full turn the base speed drops by a further share.
    static let turnSlowdown = 0.5
    /// At full turn the inner wheel may reverse to this speed.
    static let pivotReverse = 0.3
    /// Inner wheel runs back at this share of the outer one when searching.
    static let spinReverseShare = 1.0
    /// Line this far off centre (%) starts the edge guard.
    static let edgeStart = 40.0
    /// Line this far off centre (%): turn only, no forward drive.
    static let edgeFull = 80.0
    /// Extra pull toward the line at the edge.
    static let edgeGain = 1.0
    /// Extra steering from the bend ahead at full speed.
    static let lookaheadGain = 0.8
    /// Turn changes below this are noise and get smoothed.
    static let smoothBand = 0.15
    /// Share of a small turn change applied per frame; 1 = no smoothing.
    static let smoothing = 0.5
    /// Least forward speed while following, so no wheel falls in the motor dead zone.
    static let minDrive = 0.15
    /// Forward speed while the line is lost on a straight.
    static let searchSpeed = 0.25

    private let pid = PidController(kp: 1, ki: 0, kd: 0)
    private var s = LineFollowerSettings()
    /// Error of the last computed frame; NaN when no line was seen since clearLastError().
    private(set) var lastError = Double.nan
    private var lastTurn = Double.nan

    func apply(_ settings: LineFollowerSettings) {
        s = settings
    }

    func reset() {
        pid.reset()
        lastTurn = .nan
    }

    /// Forgets the last seen line position.
    func clearLastError() {
        lastError = .nan
    }

    /// Weighted error: angle plus position term, about -1.3 to 1.3.
    static func combinedError(_ r: LineTrackingResult, kAngle: Double, kPos: Double) -> Double {
        kAngle * r.angleDeg / 90.0 + kPos * r.positionPct / 100.0
    }

    /// speedScale (0-1) lowers the base speed.
    func compute(_ r: LineTrackingResult, speedScale: Double, timeMs: Int64) -> Control {
        let gain = Swift.max(0.01, s.steeringGain)
        pid.setGains(kp: 1, ki: 0, kd: s.kD)
        pid.setOutputLimit(s.maxCorrection / gain)
        // Edge guard: near the picture edge, less forward and more turn.
        let edge = LineSteering.edgeShare(r)
        let error = LineSteering.combinedError(r, kAngle: s.kAngle, kPos: s.kPos)
            + lookAhead(r, speedScale: speedScale)
            + LineSteering.edgeGain * edge * r.positionPct / 100.0
        lastError = error
        var turn = LineMath.clamp(gain * pid.update(error, timeMs: timeMs), -s.maxCorrection, s.maxCorrection)
        turn = smooth(turn)

        // Upper zones see bends early, so brake for them.
        var bend = abs(r.angleDeg)
        if !r.curveDeg.isNaN { bend = Swift.max(bend, abs(r.curveDeg)) }
        let curve = LineMath.clamp((bend - LineSteering.curveStartDeg)
            / (LineSteering.curveFullDeg - LineSteering.curveStartDeg), 0, 1)
        var base = s.baseSpeed * LineMath.clamp(speedScale, 0, 1)
            * (1 - LineSteering.curveSlowdown * curve) * (1 - edge)

        // Turn above half the max: slow down more, inner wheel may reverse.
        let sharp = LineMath.clamp((abs(turn) / s.maxCorrection - 0.5) / 0.5, 0, 1)
        base *= 1 - LineSteering.turnSlowdown * sharp
        // Slowing down for bends or a slow phone must never stop the wheels.
        if edge < 1 && speedScale > 0 { base = Swift.max(base, Swift.min(LineSteering.minDrive, s.baseSpeed)) }
        let minSpeed = Swift.min(s.minSpeed, -LineSteering.pivotReverse * sharp)
        return LineSteering.mix(base, turn, minSpeed, s.maxSpeed)
    }

    /// 0 with the line near the centre, 1 at edgeFull or beyond.
    static func edgeShare(_ r: LineTrackingResult) -> Double {
        LineMath.clamp((abs(r.positionPct) - edgeStart) / (edgeFull - edgeStart), 0, 1)
    }

    /// Steers toward the bend ahead; grows with speed.
    func lookAhead(_ r: LineTrackingResult, speedScale: Double) -> Double {
        // A sharp corner is turned on the spot, not cut early.
        if r.curveDeg.isNaN || r.hasCorner { return 0 }
        let bend = Swift.max(0, abs(r.curveDeg) - LineSteering.curveStartDeg) * LineMath.signum(r.curveDeg)
        let speed = LineMath.clamp(s.baseSpeed * LineMath.clamp(speedScale, 0, 1), 0, 1)
        return LineSteering.lookaheadGain * speed * bend / 90.0
    }

    // Small jumps (noise) are smoothed; big ones (corners) pass at once.
    private func smooth(_ value: Double) -> Double {
        var turn = value
        if !lastTurn.isNaN && abs(turn - lastTurn) < LineSteering.smoothBand {
            turn = lastTurn + LineSteering.smoothing * (turn - lastTurn)
        }
        lastTurn = turn
        return turn
    }

    /// Creeps straight ahead while the line is lost on a straight.
    func search(speedScale: Double) -> Control {
        let forward = Swift.min(s.baseSpeed, LineSteering.searchSpeed) * LineMath.clamp(speedScale, 0, 1)
        return Control(left: Float(forward), right: Float(forward))
    }

    /// Spin on the spot: outer wheel forward, inner back; above 0 turns right.
    func pivot(direction: Double, speedScale: Double) -> Control {
        let outer = Float(s.maxSpeed * LineMath.clamp(speedScale, 0, 1))
        let inner = Float(-LineSteering.spinReverseShare * Double(outer))
        return direction > 0 ? Control(left: outer, right: inner) : Control(left: inner, right: outer)
    }

    /// Left = base + turn, right = base - turn, within the speed limits.
    static func mix(_ base: Double, _ turn: Double, _ minSpeed: Double, _ maxSpeed: Double) -> Control {
        var left = base + turn
        var right = base - turn
        let high = Swift.max(left, right)
        if high > maxSpeed {
            left -= high - maxSpeed
            right -= high - maxSpeed
        }
        return Control(left: Float(LineMath.clamp(left, minSpeed, maxSpeed)),
                       right: Float(LineMath.clamp(right, minSpeed, maxSpeed)))
    }
}
