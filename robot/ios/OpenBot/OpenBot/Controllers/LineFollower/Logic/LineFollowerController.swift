import Foundation

/// Decides the motor command per frame; stops on any failure. Thread safe.
final class LineFollowerController {
    typealias StopReason = LineFollowerState.StopReason

    /// Searching this long without the line stops the robot for good.
    static let lineLostTimeoutMs: Int64 = 500
    /// Speed ramps back up over this time once the line is found.
    static let recoverRampMs: Int64 = 400
    /// No processed frame for this long while running: camera stalled.
    static let cameraTimeoutMs: Int64 = 300
    /// Line lost or confidence below this starts a turn toward the line.
    static let pivotEnter = 0.3
    /// Line seen with this confidence ends the turn.
    static let pivotExit = 0.5
    /// Last line offset (%) at least this far from centre sets the turn side.
    static let sidePosition = 20.0
    /// Wheels closer than this were going straight, so creep ahead.
    static let pivotSideMin = 0.05
    /// Robot stands still this long before turning.
    static let pivotStopMs: Int64 = 150
    /// Turning this long without the line: line ended.
    static let pivotTimeoutMs: Int64 = 6000
    /// Corner turn starts at this picture row (1 = bottom edge).
    static let cornerTriggerRow = 0.65
    /// Slowing down starts at this corner row.
    static let cornerBrakeRow = 0.35
    /// Share of speed removed at the trigger row.
    static let cornerBrakeShare = 0.5
    /// Corner must be seen this many frames in a row.
    static let cornerConfirmFrames = 3
    /// A seen corner's turn side is kept this long.
    static let cornerMemoryMs: Int64 = 800
    /// Corner last seen this low and now gone: it passed under the camera.
    static let cornerPassedRow = 0.45
    /// Corner gone this many frames in a row counts as passed.
    static let cornerPassedFrames = 2
    /// Creep time after the trigger, so the turn starts on the corner.
    static let cornerCreepMs: Int64 = 400
    /// Corners turning at least this far fold back: pivot early.
    static let sharpCornerDeg = 100.0
    /// Shorter creep for sharp corners.
    static let sharpCornerCreepMs: Int64 = 150
    /// Line within this angle counts as lined up after a corner turn.
    static let alignDeg = 45.0
    /// Gyro: a corner turn must turn at least this far before taking a line.
    static let minCornerTurnDeg = 30.0
    /// Gyro: a line this close to straight back is the old track.
    static let oldLineDeg = 30.0
    /// Gyro: sharp corner spin stays calm from this far before its angle.
    static let calmBeforeDeg = 60.0
    /// Gyro: spin stays calm until this far past the corner angle.
    static let calmAfterDeg = 30.0
    /// Frames that must agree on a corner side before it is kept after the corner.
    static let cornerSideVotes = 2
    /// Line seen this many frames in a row without a corner: forget the corner side.
    static let sideForgetFrames = 10
    /// Weight of the old mean per frame.
    static let confidenceSmoothing = 0.5

    static let stop = Control(left: 0, right: 0)

    private let steering: LineSteering
    private let lock = NSRecursiveLock()
    private var currentState = LineFollowerState.idle
    private var currentReason = StopReason.none
    private var lostSinceMs: Int64 = 0
    private var recoverStartMs: Int64 = 0
    private var pivotStartMs: Int64 = 0
    private var pivotDirection = 0.0
    // Last wheel command while following; nil until a line is seen.
    private var lastDrive: Control?
    private var lastPosition = 0.0
    private var meanConfidence = 1.0
    private var cornerFrames = 0
    private var cornerStartMs: Int64 = 0
    private var cornerDirection = 0.0
    // Turn angle (degrees) of the corner being turned, and its creep time.
    private var cornerTurnAngle = 0.0
    private var cornerCreepMs: Int64 = 0
    private var leftOldLine = false
    // Last confirmed corner: side, angle, time and row.
    private var lastCornerDirection = 0.0
    private var lastCornerTurn = 0.0
    private var lastCornerMs: Int64 = 0
    private var lastCornerRow = 0.0
    private var cornerKnown = false
    private var cornerMissed = 0
    // Frames that saw the corner on the right minus on the left.
    private var cornerVotes = 0
    // Side of the last corner seen, kept until the line is found again; 0 = unknown.
    private var cornerSide = 0.0
    private var cornerSeenMs: Int64 = 0
    // Spin start time; spin power grows the longer it lasts.
    private var spinStartMs: Int64 = 0
    // Gyro heading (degrees) now and at spin start; NaN without gyro.
    private var heading = Double.nan
    private var spinStartHeading = Double.nan
    // Side of the line end when last seen; NaN until known.
    private var lastEndPct = Double.nan
    // Last command was a spin on the spot.
    private var spinning = false
    private var wasSpinning = false

    init(steering: LineSteering) {
        self.steering = steering
    }

    var state: LineFollowerState {
        locked { currentState }
    }

    var stopReason: StopReason {
        locked { currentReason }
    }

    func applySettings(_ settings: LineFollowerSettings) {
        locked { steering.apply(settings) }
    }

    /// True when the last command spins on the spot.
    var isSpinning: Bool {
        locked { spinning }
    }

    /// Phone gyro heading in degrees, or NaN when there is no gyroscope.
    func setHeading(_ degrees: Double) {
        locked { heading = degrees }
    }

    /// Time spent spinning without a line; 0 when not spinning.
    func spinMs(nowMs: Int64) -> Int64 {
        locked { spinning ? nowMs - spinStartMs : 0 }
    }

    /// First frame arrived: the robot can start.
    func onCameraReady() {
        locked {
            if currentState == .idle { currentState = .ready }
        }
    }

    /// Returns false when not allowed (camera not ready).
    @discardableResult
    func start() -> Bool {
        locked {
            if currentState == .idle { return false }
            if currentState.isRunning { return true }
            steering.reset()
            steering.clearLastError()
            lastDrive = nil
            lastPosition = 0
            meanConfidence = 1
            cornerFrames = 0
            cornerKnown = false
            cornerMissed = 0
            cornerVotes = 0
            cornerSide = 0
            lastEndPct = .nan
            currentState = .tracking
            currentReason = .none
            return true
        }
    }

    func stop(_ why: StopReason) {
        locked {
            steering.reset()
            spinning = false
            switch why {
            case .user, .paused, .manualOverride:
                currentState = currentState == .idle ? .idle : .stopped
            case .lineEnded:
                currentState = .stopped
            default:
                currentState = .error
            }
            currentReason = why
        }
    }

    /// Motor command for one frame; speedScale is 0-1.
    func onFrame(_ r: LineTrackingResult, speedScale: Double, nowMs: Int64) -> Control {
        locked {
            wasSpinning = spinning
            spinning = false
            if currentState.isRunning {
                let seen = r.detected ? r.confidence : 0
                meanConfidence = LineFollowerController.confidenceSmoothing * meanConfidence
                    + (1 - LineFollowerController.confidenceSmoothing) * seen
            }
            switch currentState {
            case .tracking, .recovering:
                // Kept every frame, so a turn knows where the line went.
                if r.detected { remember(r) }
                let cornerSeen = r.detected && r.hasCorner
                // A missed frame only lowers the count.
                cornerFrames = cornerSeen ? cornerFrames + 1 : Swift.max(0, cornerFrames - 1)
                cornerMissed = cornerSeen ? 0 : cornerMissed + 1
                if nowMs - cornerSeenMs > LineFollowerController.cornerMemoryMs { cornerVotes = 0 }
                if cornerSeen {
                    cornerVotes += Int(LineMath.signum(r.cornerTurnDeg))
                    cornerSeenMs = nowMs
                    if abs(cornerVotes) >= LineFollowerController.cornerSideVotes {
                        cornerSide = LineMath.signum(Double(cornerVotes))
                    }
                }
                // A steady line with no corner: the old corner is behind us.
                if r.detected && cornerMissed >= LineFollowerController.sideForgetFrames { cornerSide = 0 }
                if cornerSeen && cornerFrames >= LineFollowerController.cornerConfirmFrames {
                    cornerKnown = true
                    // One bad frame must not flip the side; a tie uses this frame.
                    lastCornerDirection = LineMath.signum(cornerVotes != 0 ? Double(cornerVotes) : r.cornerTurnDeg)
                    lastCornerTurn = abs(r.cornerTurnDeg)
                    lastCornerMs = nowMs
                    lastCornerRow = r.cornerRowPct
                    if r.cornerRowPct >= LineFollowerController.cornerTriggerRow {
                        return startCorner(nowMs, speedScale * (1 - LineFollowerController.cornerBrakeShare))
                    }
                }
                // Fast robot: the corner went under the camera between frames.
                let cornerGone = cornerMissed >= LineFollowerController.cornerPassedFrames
                if cornerGone && cornerRecent(nowMs) && lastCornerRow >= LineFollowerController.cornerPassedRow {
                    return startCorner(nowMs, speedScale * (1 - LineFollowerController.cornerBrakeShare))
                }
                if shouldPivot(r, nowMs) { return pivot(nowMs) }
                if !r.detected { return lose(nowMs, speedScale) }
                return follow(r, cornerSeen ? speedScale * LineFollowerController.cornerBrake(r.cornerRowPct) : speedScale, nowMs)
            case .lineLost:
                if shouldPivot(r, nowMs) { return pivot(nowMs) }
                if r.detected { return recover(r, speedScale, nowMs) }
                if nowMs - lostSinceMs >= LineFollowerController.lineLostTimeoutMs {
                    stop(.lineEnded)
                    return LineFollowerController.stop
                }
                return creep(speedScale)
            case .pivoting:
                if r.detected && r.confidence >= LineFollowerController.pivotExit && !isOldLine(r, pivotDirection) {
                    return recover(r, speedScale, nowMs)
                }
                if nowMs - pivotStartMs >= LineFollowerController.pivotTimeoutMs {
                    stop(.lineEnded)
                    return LineFollowerController.stop
                }
                if nowMs - pivotStartMs < LineFollowerController.pivotStopMs { return LineFollowerController.stop }
                return spin(pivotDirection, speedScale, nowMs, r.detected)
            case .cornerTurn:
                return cornerTurn(r, nowMs, speedScale)
            default:
                return LineFollowerController.stop
            }
        }
    }

    /// Watchdog; true when it just stopped the robot.
    func check(nowMs: Int64, lastFrameMs: Int64, connected: Bool) -> Bool {
        locked {
            if !currentState.isRunning { return false }
            if !connected {
                stop(.connectionLost)
                return true
            }
            if nowMs - lastFrameMs > LineFollowerController.cameraTimeoutMs {
                stop(.cameraStalled)
                return true
            }
            let lostTooLong = currentState == .lineLost
                && nowMs - lostSinceMs >= LineFollowerController.lineLostTimeoutMs
            let pivotTooLong = currentState == .pivoting
                && nowMs - pivotStartMs >= LineFollowerController.pivotTimeoutMs
            let cornerTooLong = currentState == .cornerTurn
                && nowMs - cornerStartMs >= cornerTimeoutMs()
            if lostTooLong || pivotTooLong || cornerTooLong {
                stop(.lineEnded)
                return true
            }
            return false
        }
    }

    // 1 far from the corner, less as it gets closer.
    static func cornerBrake(_ rowPct: Double) -> Double {
        let near = (rowPct - cornerBrakeRow) / (cornerTriggerRow - cornerBrakeRow)
        return 1 - cornerBrakeShare * Swift.max(0, Swift.min(1, near))
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func follow(_ r: LineTrackingResult, _ speedScale: Double, _ nowMs: Int64) -> Control {
        var ramp = 1.0
        if currentState == .recovering {
            let progress = Double(nowMs - recoverStartMs) / Double(LineFollowerController.recoverRampMs)
            if progress >= 1 { currentState = .tracking }
            ramp = 0.4 + 0.6 * Swift.min(1, Swift.max(0, progress))
        }
        let drive = steering.compute(r, speedScale: speedScale * ramp, timeMs: r.timestampMs)
        lastDrive = drive
        remember(r)
        return drive
    }

    private func recover(_ r: LineTrackingResult, _ speedScale: Double, _ nowMs: Int64) -> Control {
        steering.reset()
        cornerSide = 0
        currentState = .recovering
        recoverStartMs = nowMs
        let drive = steering.compute(r, speedScale: speedScale * 0.4, timeMs: r.timestampMs)
        lastDrive = drive
        remember(r)
        return drive
    }

    private func remember(_ r: LineTrackingResult) {
        lastPosition = r.positionPct
        if !r.endPositionPct.isNaN { lastEndPct = r.endPositionPct }
    }

    private func cornerRecent(_ nowMs: Int64) -> Bool {
        cornerKnown && nowMs - lastCornerMs <= LineFollowerController.cornerMemoryMs
    }

    // 1 right, -1 left, 0 unknown; from corner, line end, line, wheels.
    private func turnSide(_ nowMs: Int64) -> Double {
        guard let drive = lastDrive else { return 0 }
        if cornerRecent(nowMs) && lastCornerDirection != 0 { return lastCornerDirection }
        // Corner side kept until the line is found again; a single sighting only briefly.
        if cornerSide != 0 { return cornerSide }
        if cornerVotes != 0 && nowMs - cornerSeenMs <= LineFollowerController.cornerMemoryMs {
            return LineMath.signum(Double(cornerVotes))
        }
        if abs(lastEndPct) >= LineFollowerController.sidePosition { return LineMath.signum(lastEndPct) }
        if abs(lastPosition) >= LineFollowerController.sidePosition { return LineMath.signum(lastPosition) }
        let diff = Double(drive.getLeft() - drive.getRight())
        return abs(diff) < LineFollowerController.pivotSideMin ? 0 : LineMath.signum(diff)
    }

    // Line gone or barely seen while turning (overshot corner).
    private func shouldPivot(_ r: LineTrackingResult, _ nowMs: Int64) -> Bool {
        (!r.detected || meanConfidence < LineFollowerController.pivotEnter) && turnSide(nowMs) != 0
    }

    // Stops first; the turn starts after pivotStopMs.
    private func pivot(_ nowMs: Int64) -> Control {
        currentState = .pivoting
        pivotStartMs = nowMs
        pivotDirection = turnSide(nowMs)
        steering.reset()
        return LineFollowerController.stop
    }

    // Corner reached: creep onto it, stop, then spin toward the new line.
    private func startCorner(_ nowMs: Int64, _ speedScale: Double) -> Control {
        currentState = .cornerTurn
        cornerStartMs = nowMs
        cornerDirection = lastCornerDirection
        cornerTurnAngle = lastCornerTurn
        cornerCreepMs = cornerTurnAngle >= LineFollowerController.sharpCornerDeg
            ? LineFollowerController.sharpCornerCreepMs
            : LineFollowerController.cornerCreepMs
        cornerKnown = false
        cornerVotes = 0
        cornerSide = 0
        leftOldLine = false
        cornerFrames = 0
        steering.reset()
        return steering.search(speedScale: speedScale)
    }

    private func cornerTurn(_ r: LineTrackingResult, _ nowMs: Int64, _ speedScale: Double) -> Control {
        let t = nowMs - cornerStartMs
        if t < cornerCreepMs { return steering.search(speedScale: speedScale) }
        if t < cornerCreepMs + LineFollowerController.pivotStopMs { return LineFollowerController.stop }
        if t >= cornerTimeoutMs() {
            stop(.lineEnded)
            return LineFollowerController.stop
        }
        let aligned = r.detected && abs(r.angleDeg) <= LineFollowerController.alignDeg
        // The old line looks lined up at first; wait until the spin turned away.
        let turned = turnedDeg()
        if turned.isNaN ? !aligned : turned >= LineFollowerController.minCornerTurnDeg { leftOldLine = true }
        if leftOldLine && aligned && r.confidence >= LineFollowerController.pivotExit
            && !isOldLine(r, cornerDirection) {
            return recover(r, speedScale, nowMs)
        }
        // Sharp corner: no power ramp near its angle, to avoid blur.
        let calm = cornerTurnAngle >= LineFollowerController.sharpCornerDeg
            && !turned.isNaN
            && turned >= cornerTurnAngle - LineFollowerController.calmBeforeDeg
            && turned <= cornerTurnAngle + LineFollowerController.calmAfterDeg
        return spin(cornerDirection, speedScale, nowMs, r.detected || calm)
    }

    // calm restarts the power ramp, so the robot slows down near a line.
    private func spin(_ direction: Double, _ speedScale: Double, _ nowMs: Int64, _ calm: Bool) -> Control {
        if !wasSpinning { spinStartHeading = heading }
        if !wasSpinning || calm { spinStartMs = nowMs }
        spinning = true
        return steering.pivot(direction: direction, speedScale: speedScale)
    }

    // How far the current spin has turned (gyro); NaN when unknown.
    private func turnedDeg() -> Double {
        if !wasSpinning || heading.isNaN || spinStartHeading.isNaN { return .nan }
        return abs(heading - spinStartHeading)
    }

    // Line points back the way the robot came: the old track.
    private func isOldLine(_ r: LineTrackingResult, _ direction: Double) -> Bool {
        let turned = turnedDeg()
        if turned.isNaN { return false }
        let lineDeg = LineMath.signum(direction) * turned + r.angleDeg
        let fromStart = abs((lineDeg.truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180)
        return fromStart >= 180 - LineFollowerController.oldLineDeg
    }

    private func cornerTimeoutMs() -> Int64 {
        cornerCreepMs + LineFollowerController.pivotStopMs + LineFollowerController.pivotTimeoutMs
    }

    private func lose(_ nowMs: Int64, _ speedScale: Double) -> Control {
        currentState = .lineLost
        lostSinceMs = nowMs
        steering.reset()
        return creep(speedScale)
    }

    // Line never seen since start: stay still.
    private func creep(_ speedScale: Double) -> Control {
        if lastDrive == nil { return LineFollowerController.stop }
        return steering.search(speedScale: speedScale)
    }
}
