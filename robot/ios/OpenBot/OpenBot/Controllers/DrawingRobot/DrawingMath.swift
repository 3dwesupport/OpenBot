//
// Draw & Drive: plans the path through a drawn line and steers the robot along it.
// This is the same logic, with the same numbers, as PathPlanner, PathFollower and StartFrame in the Android app.
// Change both together.
//

import Foundation
import CoreGraphics
import simd

/// Turns a finger stroke into the waypoints the robot drives through.
enum PathPlanner {
    /// Stroke points closer than this (meters) to the simplified line are dropped.
    static let simplifyTolerance: Float = 0.02
    /// Anything shorter (meters) is a tap, not a drawing.
    static let minPathLength: Float = 0.2
    /// The start direction is taken from this much (meters) of the line, so a shaky start doesn't matter.
    static let startDirectionLength: Float = 0.1

    /// The direction the line starts in, which is where the robot has to face.
    ///
    /// - Returns: radians to the right of screen up
    static func startHeading(_ stroke: [CGPoint], areaSize: Float) -> Float {
        guard let origin = stroke.first else {
            return 0
        }
        var ahead = origin
        var remaining = CGFloat(startDirectionLength / areaSize)
        for next in stroke.dropFirst() where remaining > 0 {
            let step = hypot(next.x - ahead.x, next.y - ahead.y)
            guard step > 0 else {
                continue
            }
            // Fast strokes have few points, so stop in between them.
            let t = min(1, remaining / step)
            ahead = CGPoint(x: ahead.x + t * (next.x - ahead.x), y: ahead.y + t * (next.y - ahead.y))
            remaining -= step
        }
        return Float(atan2(ahead.x - origin.x, origin.y - ahead.y))
    }

    /// - Parameters:
    ///   - stroke: points as fractions of the grid, y pointing down, in drawing order
    ///   - areaSize: size of the floor area the grid stands for, in meters
    /// - Returns: waypoints in meters relative to the first stroke point, x to the right and y forward (screen up),
    ///   without the start itself; empty if the stroke is too short to drive
    static func plan(_ stroke: [CGPoint], areaSize: Float) -> [SIMD2<Float>] {
        guard stroke.count >= 2, let origin = stroke.first else {
            return []
        }
        let points = stroke.map { SIMD2<Float>(Float($0.x - origin.x), Float(origin.y - $0.y)) * areaSize }
        let simplified = simplify(points, tolerance: simplifyTolerance)
        let length = zip(simplified, simplified.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        return length < minPathLength ? [] : Array(simplified.dropFirst())
    }

    /// In meters, from the start through all the waypoints.
    static func drivingLength(_ waypoints: [SIMD2<Float>]) -> Float {
        zip([SIMD2<Float>(0, 0)] + waypoints, waypoints).reduce(0) { $0 + simd_distance($1.0, $1.1) }
    }

    /// Ramer–Douglas–Peucker. Iterative, since a long stroke can have thousands of points.
    private static func simplify(_ points: [SIMD2<Float>], tolerance: Float) -> [SIMD2<Float>] {
        var keep = Array(repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var ranges = [(0, points.count - 1)]
        while let (first, last) = ranges.popLast() {
            var farthest: Int?
            var farthestDistance = tolerance
            for i in first..<last where i > first {
                let distance = distance(points[i], toSegment: points[first], points[last])
                if distance > farthestDistance {
                    farthest = i
                    farthestDistance = distance
                }
            }
            if let farthest = farthest {
                keep[farthest] = true
                ranges.append((first, farthest))
                ranges.append((farthest, last))
            }
        }
        return zip(points, keep).filter { $0.1 }.map { $0.0 }
    }

    private static func distance(_ point: SIMD2<Float>, toSegment start: SIMD2<Float>, _ end: SIMD2<Float>) -> Float {
        let segment = end - start
        let lengthSquared = simd_length_squared(segment)
        guard lengthSquared > 0 else {
            return simd_distance(point, start)
        }
        let t = max(0, min(1, simd_dot(point - start, segment) / lengthSquared))
        return simd_distance(point, start + t * segment)
    }
}

/// Motor command, each side from -1 (full reverse) to 1 (full forward).
struct DriveControl: Equatable {
    static let stop = DriveControl(left: 0, right: 0)

    let left: Float
    let right: Float

    init(left: Float, right: Float) {
        self.left = max(-1, min(1, left))
        self.right = max(-1, min(1, right))
    }

    /// Android drives in its normal speed mode, which never gives the motors more than this.
    static let maxMotorCommand: Float = SpeedMode.NORMAL.rawValue

    /// The values sent to the robot, where 255 is full power.
    var motorCommand: (left: Int, right: Int) {
        let scale = 255 / DriveControl.maxMotorCommand
        let limited = DriveControl(left: left * scale, right: right * scale)
        return (Int(limited.left * DriveControl.maxMotorCommand), Int(limited.right * DriveControl.maxMotorCommand))
    }
}

/// Steers the robot through a list of waypoints, one after the other.
///
/// Positions are in meters from the start of the line, as on the drawing: x to the right, y up. Heading is in radians,
/// 0 along y and growing towards x. Expects about 30 updates a second.
struct PathFollower {
    enum Status {
        case following, finished, offCourse, stuck
    }

    // Control values are fractions of the full motor command (255).
    /// Below this the motors only hum.
    private static let minSpeed: Float = 0.4
    private static let turnGain: Float = 0.6
    private static let maxTurn: Float = 0.4
    private static let minTurnInPlace: Float = 0.4

    /// Beyond this the robot rotates on the spot instead of driving a curve.
    private static let turnInPlaceAngle: Float = 0.7
    private static let waypointRadius: Float = 0.08
    // Corners and the end are approached slowly, so the robot doesn't cut or overshoot them.
    private static let cornerAngle: Float = 0.6
    private static let cornerRadius: Float = 0.05
    private static let slowDownDistance: Float = 0.3
    /// This far from the line, or this much further from a waypoint than the closest approach, means the robot is lost.
    private static let offCourseDistance: Float = 0.3

    // Turning in place and starting off need more torque than driving, and how much more depends on the floor and
    // the battery. If the robot hasn't moved over a window of updates, push harder.
    private static let stallWindowUpdates = 5
    /// The robot needs a moment to react to a new kind of movement.
    private static let reactionUpdates = 10
    private static let stallMinMove: Float = 0.005
    private static let stallMinTurn: Float = 0.025
    private static let boostStep: Float = 0.07
    private static let maxBoost: Float = 0.4

    // At 30 updates per second: 3 s without any movement, or 10 s without getting closer.
    private static let stuckUpdates = 90
    private static let noProgressUpdates = 300
    private static let minProgress: Float = 0.01

    private let waypoints: [SIMD2<Float>]
    private let maxSpeed: Float
    private let slowApproach: [Bool]
    /// Unit vector along the segment that ends at each waypoint.
    private let segmentDirections: [SIMD2<Float>]
    private var targetIndex = 0
    private var closestDistance = Float.greatestFiniteMagnitude
    private(set) var status = Status.following

    private var windowPosition = SIMD2<Float>(0, 0)
    private var windowHeading: Float = 0
    private var windowUpdates = -PathFollower.reactionUpdates
    private var stalledUpdates = 0
    private var isTurning = false
    // Kept apart, so a hard turn doesn't make the robot drive faster than the user chose.
    private var turnBoost: Float = 0
    private var driveBoost: Float = 0

    private var progressDistance = Float.greatestFiniteMagnitude
    private var updatesWithoutProgress = 0

    /// - Parameters:
    ///   - waypoints: in meters from the robot's start, as returned by `PathPlanner`; must not be empty
    ///   - maxSpeed: as a fraction of the full motor command
    init(waypoints: [SIMD2<Float>], maxSpeed: Float) {
        precondition(!waypoints.isEmpty, "No waypoints to follow")
        self.waypoints = waypoints
        self.maxSpeed = maxSpeed
        slowApproach = PathFollower.findSlowApproachPoints(waypoints)
        segmentDirections = zip([SIMD2<Float>(0, 0)] + waypoints, waypoints).map { previous, current in
            let length = simd_distance(previous, current)
            return length == 0 ? SIMD2<Float>(0, 0) : (current - previous) / length
        }
    }

    /// Call after the robot was paused, so the pause doesn't count as being stuck.
    mutating func resume() {
        restartStallCheck()
        stalledUpdates = 0
    }

    /// The control to apply now; stops once the path is finished, or the robot is lost or stuck.
    mutating func update(position: SIMD2<Float>, heading: Float) -> DriveControl {
        guard status == .following else {
            return .stop
        }
        while hasReachedTarget(position) {
            targetIndex += 1
            if targetIndex == waypoints.count {
                status = .finished
                return .stop
            }
            closestDistance = .greatestFiniteMagnitude
            progressDistance = .greatestFiniteMagnitude
        }

        let target = waypoints[targetIndex]
        let distance = simd_distance(position, target)
        closestDistance = min(closestDistance, distance)
        if distance > closestDistance + PathFollower.offCourseDistance || distanceToLine(position) > PathFollower.offCourseDistance {
            status = .offCourse
            return .stop
        }

        let bearing = atan2(target.x - position.x, target.y - position.y)
        let headingError = PathFollower.normalizeAngle(bearing - heading)
        let wasTurning = isTurning
        isTurning = abs(headingError) > PathFollower.turnInPlaceAngle
        if isTurning != wasTurning {
            restartStallCheck()
        }
        trackStall(position: position, heading: heading)
        trackProgress(distance: distance)
        if stalledUpdates >= PathFollower.stuckUpdates || updatesWithoutProgress >= PathFollower.noProgressUpdates {
            status = .stuck
            return .stop
        }
        return steer(headingError: headingError, distance: distance)
    }

    /// Distance to the part of the line the robot is driving along now.
    private func distanceToLine(_ position: SIMD2<Float>) -> Float {
        let start = targetIndex == 0 ? SIMD2<Float>(0, 0) : waypoints[targetIndex - 1]
        let direction = segmentDirections[targetIndex]
        let along = max(0, min(simd_distance(start, waypoints[targetIndex]), simd_dot(position - start, direction)))
        return simd_distance(position, start + along * direction)
    }

    /// Close enough, or already past the waypoint along the segment leading to it.
    private func hasReachedTarget(_ position: SIMD2<Float>) -> Bool {
        let target = waypoints[targetIndex]
        let radius = slowApproach[targetIndex] ? PathFollower.cornerRadius : PathFollower.waypointRadius
        return simd_distance(position, target) < radius || simd_dot(target - position, segmentDirections[targetIndex]) < 0
    }

    private mutating func restartStallCheck() {
        windowUpdates = -PathFollower.reactionUpdates
    }

    private mutating func trackStall(position: SIMD2<Float>, heading: Float) {
        windowUpdates += 1
        if windowUpdates <= 0 {
            startStallWindow(position: position, heading: heading)
            return
        }
        guard windowUpdates >= PathFollower.stallWindowUpdates else {
            return
        }
        let moved = simd_distance(position, windowPosition)
        let turned = abs(PathFollower.normalizeAngle(heading - windowHeading))
        if moved < PathFollower.stallMinMove && turned < PathFollower.stallMinTurn {
            stalledUpdates += PathFollower.stallWindowUpdates
            if isTurning {
                turnBoost = min(PathFollower.maxBoost, turnBoost + PathFollower.boostStep)
            } else {
                driveBoost = min(PathFollower.maxBoost, driveBoost + PathFollower.boostStep)
            }
        } else {
            stalledUpdates = 0
        }
        startStallWindow(position: position, heading: heading)
        windowUpdates = 0
    }

    private mutating func startStallWindow(position: SIMD2<Float>, heading: Float) {
        windowPosition = position
        windowHeading = heading
    }

    /// Moving is not enough: the robot could be spinning around or driving in circles.
    private mutating func trackProgress(distance: Float) {
        if distance < progressDistance - PathFollower.minProgress {
            progressDistance = distance
            updatesWithoutProgress = 0
        } else {
            updatesWithoutProgress += 1
        }
    }

    private func steer(headingError: Float, distance: Float) -> DriveControl {
        let turn = max(-PathFollower.maxTurn, min(PathFollower.maxTurn, PathFollower.turnGain * headingError))
        let misalignment = abs(headingError)

        if isTurning {
            let rotation = max(PathFollower.minTurnInPlace + turnBoost, abs(turn)) * (headingError < 0 ? -1 : 1)
            return DriveControl(left: rotation, right: -rotation)
        }

        var speed = maxSpeed * (1 - misalignment / PathFollower.turnInPlaceAngle)
        if slowApproach[targetIndex] {
            speed = min(speed, maxSpeed * distance / PathFollower.slowDownDistance)
        }
        speed = max(speed, PathFollower.minSpeed + driveBoost)
        return DriveControl(left: speed + turn, right: speed - turn)
    }

    private static func findSlowApproachPoints(_ waypoints: [SIMD2<Float>]) -> [Bool] {
        var slowApproach = Array(repeating: false, count: waypoints.count)
        var previous = SIMD2<Float>(0, 0)
        for i in 0..<(waypoints.count - 1) {
            let incoming = waypoints[i] - previous
            let outgoing = waypoints[i + 1] - waypoints[i]
            let corner = normalizeAngle(atan2(outgoing.x, outgoing.y) - atan2(incoming.x, incoming.y))
            slowApproach[i] = abs(corner) > cornerAngle
            previous = waypoints[i]
        }
        slowApproach[waypoints.count - 1] = true
        return slowApproach
    }

    /// Maps an angle to (-pi, pi].
    private static func normalizeAngle(_ angle: Float) -> Float {
        let wrapped = angle - 2 * .pi * ((angle + .pi) / (2 * .pi)).rounded(.down)
        return wrapped == -.pi ? .pi : wrapped
    }
}

/// Turns ARKit camera poses into positions on the drawing. The robot starts in the direction the line starts in.
struct StartPose {
    private let point: SIMD2<Float>
    /// Up on the drawing, as a direction on the floor.
    private let up: SIMD2<Float>

    /// - Parameter startHeading: where the robot faces on the drawing, in radians to the right of up
    init(position: simd_float3, orientation: simd_quatf, startHeading: Float) {
        point = StartPose.floorPoint(position)
        let forward = StartPose.floorForward(orientation)
        up = cos(startHeading) * forward + sin(startHeading) * SIMD2<Float>(forward.y, -forward.x)
    }

    /// Meters to the right and up from the start of the line, and radians to the right of up.
    func relative(position: simd_float3, orientation: simd_quatf) -> (position: SIMD2<Float>, heading: Float) {
        let right = SIMD2<Float>(-up.y, up.x)
        let moved = StartPose.floorPoint(position) - point
        let direction = StartPose.floorForward(orientation)
        return (SIMD2<Float>(simd_dot(moved, right), simd_dot(moved, up)),
                atan2(simd_dot(direction, right), simd_dot(direction, up)))
    }

    /// Floor positions are (x, z) of ARKit world coordinates, in meters.
    private static func floorPoint(_ position: simd_float3) -> SIMD2<Float> {
        SIMD2<Float>(position.x, position.z)
    }

    /// The back camera looks where the robot drives, however the phone is turned.
    private static func floorForward(_ orientation: simd_quatf) -> SIMD2<Float> {
        let forward = orientation.act(simd_float3(0, 0, -1))
        let flat = SIMD2<Float>(forward.x, forward.z)
        let length = simd_length(flat)
        return length > 1e-4 ? flat / length : SIMD2<Float>(0, -1)
    }
}
