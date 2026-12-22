//
// Draw & Drive: plans the path through a drawn line and steers the robot along it.
// This is the same logic, with the same numbers, as PathPlanner and PathFollower in the Android app.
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
/// Positions are in meters in the frame the robot started in: x to the right, y forward. Heading is in radians,
/// 0 along y and growing towards x. Expects about 30 updates a second.
struct PathFollower {
    enum Status {
        case following, finished, offCourse
    }

    // Control values are fractions of the full motor command (255).
    static let defaultMaxSpeed: Float = 0.6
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
    /// Getting this much further from a waypoint than the closest approach means the robot is lost.
    private static let offCourseDistance: Float = 0.3

    // Turning in place and starting off need more torque than driving, and how much more depends on the floor and
    // the battery. If the robot hasn't moved over a window of updates, push harder.
    private static let stallWindowUpdates = 10
    private static let stallMinMove: Float = 0.01
    private static let stallMinTurn: Float = 0.05
    private static let boostStep: Float = 0.05
    private static let maxBoost: Float = 0.4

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
    private var windowUpdates = 0
    private var boost: Float = 0

    /// - Parameters:
    ///   - waypoints: in meters from the robot's start, as returned by `PathPlanner`; must not be empty
    ///   - maxSpeed: as a fraction of the full motor command
    init(waypoints: [SIMD2<Float>], maxSpeed: Float = PathFollower.defaultMaxSpeed) {
        precondition(!waypoints.isEmpty, "No waypoints to follow")
        self.waypoints = waypoints
        self.maxSpeed = maxSpeed
        slowApproach = PathFollower.findSlowApproachPoints(waypoints)
        segmentDirections = zip([SIMD2<Float>(0, 0)] + waypoints, waypoints).map { previous, current in
            let length = simd_distance(previous, current)
            return length == 0 ? SIMD2<Float>(0, 0) : (current - previous) / length
        }
    }

    /// The control to apply now; stops once the path is finished or the robot is off course.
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
        }

        let target = waypoints[targetIndex]
        let distance = simd_distance(position, target)
        closestDistance = min(closestDistance, distance)
        if distance > closestDistance + PathFollower.offCourseDistance {
            status = .offCourse
            return .stop
        }

        trackStall(position: position, heading: heading)
        let bearing = atan2(target.x - position.x, target.y - position.y)
        return steer(headingError: PathFollower.normalizeAngle(bearing - heading), distance: distance)
    }

    /// Close enough, or already past the waypoint along the segment leading to it.
    private func hasReachedTarget(_ position: SIMD2<Float>) -> Bool {
        let target = waypoints[targetIndex]
        let radius = slowApproach[targetIndex] ? PathFollower.cornerRadius : PathFollower.waypointRadius
        return simd_distance(position, target) < radius || simd_dot(target - position, segmentDirections[targetIndex]) < 0
    }

    private mutating func trackStall(position: SIMD2<Float>, heading: Float) {
        windowUpdates += 1
        guard windowUpdates >= PathFollower.stallWindowUpdates else {
            return
        }
        let moved = simd_distance(position, windowPosition)
        let turned = abs(PathFollower.normalizeAngle(heading - windowHeading))
        if moved < PathFollower.stallMinMove && turned < PathFollower.stallMinTurn {
            boost = min(PathFollower.maxBoost, boost + PathFollower.boostStep)
        }
        windowPosition = position
        windowHeading = heading
        windowUpdates = 0
    }

    private func steer(headingError: Float, distance: Float) -> DriveControl {
        let turn = max(-PathFollower.maxTurn, min(PathFollower.maxTurn, PathFollower.turnGain * headingError))
        let misalignment = abs(headingError)

        if misalignment > PathFollower.turnInPlaceAngle {
            let rotation = max(PathFollower.minTurnInPlace + boost, abs(turn)) * (headingError < 0 ? -1 : 1)
            return DriveControl(left: rotation, right: -rotation)
        }

        var speed = maxSpeed * (1 - misalignment / PathFollower.turnInPlaceAngle)
        if slowApproach[targetIndex] {
            speed = min(speed, maxSpeed * distance / PathFollower.slowDownDistance)
        }
        speed = max(speed, PathFollower.minSpeed + boost)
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

/// Where the robot was when it started. Turns ARKit camera poses into the frame `PathFollower` works in.
struct StartPose {
    private let point: SIMD2<Float>
    private let forward: SIMD2<Float>

    init(position: simd_float3, orientation: simd_quatf) {
        point = StartPose.floorPoint(position)
        forward = StartPose.floorForward(orientation)
    }

    /// Meters to the right and forward of the start, and radians to the right of the start's direction.
    func relative(position: simd_float3, orientation: simd_quatf) -> (position: SIMD2<Float>, heading: Float) {
        let right = SIMD2<Float>(-forward.y, forward.x)
        let moved = StartPose.floorPoint(position) - point
        let direction = StartPose.floorForward(orientation)
        return (SIMD2<Float>(simd_dot(moved, right), simd_dot(moved, forward)),
                atan2(simd_dot(direction, right), simd_dot(direction, forward)))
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
