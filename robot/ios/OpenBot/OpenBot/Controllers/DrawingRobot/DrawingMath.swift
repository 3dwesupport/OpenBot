//
// Drawing robot: turns a shape drawn on the screen into straight lines and drives them with ARKit tracking.
//

import Foundation
import CoreGraphics
import simd

/// Built-in shapes. Each is one continuous line, because the pen can't be lifted.
enum DrawingShape: Int, CaseIterable {
    case square, triangle, star, house, circle

    /// Points in a unit box, y pointing down (screen coordinates). The first point is where the robot starts.
    var points: [CGPoint] {
        switch self {
        case .square:
            return [CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
        case .triangle:
            let h = CGFloat(sqrt(3.0) / 2)
            return [CGPoint(x: 0, y: h), CGPoint(x: 0.5, y: 0), CGPoint(x: 1, y: h), CGPoint(x: 0, y: h)]
        case .star:
            return (0...5).map { i in
                let angle = -Double.pi / 2 + Double(i) * 4 * Double.pi / 5
                return CGPoint(x: 0.5 + 0.5 * cos(angle), y: 0.5 + 0.5 * sin(angle))
            }
        case .house:
            return [CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0.45), CGPoint(x: 0.5, y: 0), CGPoint(x: 1, y: 0.45), CGPoint(x: 1, y: 1),
                    CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 0.45), CGPoint(x: 0, y: 0.45), CGPoint(x: 1, y: 1)]
        case .circle:
            // A 12-sided polygon: the robot drives straight lines and turns on the spot.
            return (0...12).map { i in
                let angle = Double.pi / 2 + Double(i) * 2 * Double.pi / 12
                return CGPoint(x: 0.5 + 0.5 * cos(angle), y: 0.5 + 0.5 * sin(angle))
            }
        }
    }
}

enum DrawingMath {
    /// Corners closer than this (as a fraction of the drawing size) to a straight line are dropped.
    static let simplifyTolerance: CGFloat = 0.025
    /// Lines shorter than this (fraction of the drawing size) are merged into the next one.
    static let minSegment: CGFloat = 0.03
    /// More lines than this would take very long to draw.
    static let maxPoints = 60

    /// Scales and centers a stroke into a unit box (longest side 1) and simplifies it into straight lines.
    /// Returns nil when the stroke is too small to draw.
    static func prepare(_ stroke: [CGPoint]) -> [CGPoint]? {
        guard let first = stroke.first else {
            return nil
        }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in stroke {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let side = max(maxX - minX, maxY - minY)
        guard side > 0 else {
            return nil
        }
        let offsetX = (side - (maxX - minX)) / 2, offsetY = (side - (maxY - minY)) / 2
        let unit = stroke.map { CGPoint(x: ($0.x - minX + offsetX) / side, y: ($0.y - minY + offsetY) / side) }
        var points = simplify(unit, tolerance: simplifyTolerance)
        points = dropShortSegments(points, minLength: minSegment)
        if points.count > maxPoints {
            points = simplify(points, tolerance: simplifyTolerance * 3)
        }
        guard points.count >= 2, points.count <= maxPoints else {
            return nil
        }
        return points
    }

    /// Ramer–Douglas–Peucker line simplification.
    static func simplify(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard points.count > 2, let a = points.first, let b = points.last else {
            return points
        }
        var index = 0
        var maxDistance: CGFloat = 0
        for i in 1..<(points.count - 1) {
            let d = distance(points[i], toSegment: a, b)
            if d > maxDistance {
                maxDistance = d
                index = i
            }
        }
        guard maxDistance > tolerance else {
            return [a, b]
        }
        let left = simplify(Array(points[0...index]), tolerance: tolerance)
        let right = simplify(Array(points[index...]), tolerance: tolerance)
        return Array(left.dropLast()) + right
    }

    static func dropShortSegments(_ points: [CGPoint], minLength: CGFloat) -> [CGPoint] {
        guard let first = points.first else {
            return points
        }
        var result = [first]
        for p in points.dropFirst() {
            if hypot(p.x - result.last!.x, p.y - result.last!.y) >= minLength {
                result.append(p)
            }
        }
        // Always end where the drawing ends.
        if let last = points.last, result.count > 1, result.last != last {
            result[result.count - 1] = last
        }
        return result
    }

    private static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    // MARK: - Floor coordinates
    // Positions on the floor are (x, z) of ARKit world coordinates, in meters.

    /// The phone's forward direction flattened onto the floor. The back camera looks where the robot drives.
    static func floorForward(_ orientation: simd_quatf) -> SIMD2<Float> {
        let forward = orientation.act(simd_float3(0, 0, -1))
        let flat = SIMD2<Float>(forward.x, forward.z)
        let length = simd_length(flat)
        return length > 1e-4 ? flat / length : SIMD2<Float>(0, -1)
    }

    /// The robot's right-hand side on the floor.
    static func floorRight(_ forward: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2<Float>(-forward.y, forward.x)
    }

    /// The pen sits at the robot's center of rotation, `penOffset` meters behind the camera.
    static func penPosition(camera: simd_float3, forward: SIMD2<Float>, penOffset: Float) -> SIMD2<Float> {
        SIMD2<Float>(camera.x, camera.z) - forward * penOffset
    }

    /// Lays the drawing out on the floor: its first point at the pen, "up" on the screen straight ahead of the robot.
    static func floorWaypoints(unit: [CGPoint], size: Float, pen: SIMD2<Float>, forward: SIMD2<Float>) -> [SIMD2<Float>] {
        guard let first = unit.first else {
            return []
        }
        let right = floorRight(forward)
        return unit.map { p in
            let dx = Float(p.x - first.x) * size
            let up = Float(first.y - p.y) * size
            return pen + right * dx + forward * up
        }
    }

    /// Maps a floor position back into the drawing's unit box, for showing progress on the screen.
    static func unitPoint(floor point: SIMD2<Float>, unitStart: CGPoint, size: Float, start: SIMD2<Float>, forward: SIMD2<Float>) -> CGPoint {
        let d = point - start
        let dx = simd_dot(d, floorRight(forward)) / size
        let up = simd_dot(d, forward) / size
        return CGPoint(x: unitStart.x + CGFloat(dx), y: unitStart.y - CGFloat(up))
    }

    /// Angle from the robot's heading to `direction`, in (-pi, pi]. Positive means the target is to the left.
    /// Same convention as `PointGoalMath.deltaYaw`.
    static func headingError(forward: SIMD2<Float>, direction: SIMD2<Float>) -> Float {
        var yaw = atan2(forward.y, forward.x) - atan2(direction.y, direction.x)
        if yaw > .pi {
            yaw -= 2 * .pi
        } else if yaw <= -.pi {
            yaw += 2 * .pi
        }
        return yaw
    }
}

/// Motor command, each side from -1 (full reverse) to 1 (full forward), before the power setting is applied.
enum DrawingCommand: Equatable {
    case motors(left: Float, right: Float)
    case finished
}

/// Drives the pen through a list of floor points: turn on the spot to face the next corner, then drive
/// straight to it with small steering corrections. Uses measured positions, so wheel slip is corrected.
struct DrawingController {
    enum Phase {
        case turning, driving
    }

    /// Start driving once the heading is this close (radians).
    static let turnTolerance: Float = 4 * .pi / 180
    /// While driving, a heading error larger than this stops and turns again.
    static let returnThreshold: Float = 25 * .pi / 180
    /// A corner counts as reached within this distance (meters).
    static let arriveDistance: Float = 0.015
    /// Close to a corner, heading corrections are switched off so the robot doesn't swerve around it.
    static let noSteerDistance: Float = 0.05

    // Gains, as a fraction of the power setting.
    static let turnGain: Float = 1.5          // per radian
    static let minTurn: Float = 0.6
    static let driveGain: Float = 5           // per meter
    static let minDrive: Float = 0.6
    static let steerGain: Float = 1.2         // per radian
    static let maxSteer: Float = 0.3

    let waypoints: [SIMD2<Float>]
    private(set) var target = 1
    private(set) var phase = Phase.turning

    init(waypoints: [SIMD2<Float>]) {
        self.waypoints = waypoints
    }

    /// 1-based number of the line being drawn.
    var currentLine: Int {
        min(target, lineCount)
    }

    var lineCount: Int {
        max(0, waypoints.count - 1)
    }

    var isFinished: Bool {
        target >= waypoints.count
    }

    mutating func step(pen: SIMD2<Float>, forward: SIMD2<Float>) -> DrawingCommand {
        while target < waypoints.count {
            let from = waypoints[target - 1]
            let goal = waypoints[target]
            let toGoal = goal - pen
            let distance = simd_length(toGoal)
            let segment = goal - from
            let segmentLength = simd_length(segment)
            let along = segmentLength > 1e-6 ? simd_dot(pen - from, segment / segmentLength) : segmentLength
            let reached = distance < DrawingController.arriveDistance || (phase == .driving && along >= segmentLength)
            if reached {
                target += 1
                phase = .turning
                continue
            }

            let error = DrawingMath.headingError(forward: forward, direction: toGoal)
            if phase == .driving && abs(error) > DrawingController.returnThreshold && distance > DrawingController.noSteerDistance {
                phase = .turning
            }
            if phase == .turning {
                if abs(error) > DrawingController.turnTolerance {
                    let power = min(1, max(DrawingController.minTurn, DrawingController.turnGain * abs(error)))
                    // Positive error: the corner is to the left, so the left wheels go back.
                    return error > 0 ? .motors(left: -power, right: power) : .motors(left: power, right: -power)
                }
                phase = .driving
            }

            let speed = min(1, max(DrawingController.minDrive, DrawingController.driveGain * distance))
            var steer: Float = 0
            if distance > DrawingController.noSteerDistance {
                steer = max(-DrawingController.maxSteer, min(DrawingController.maxSteer, DrawingController.steerGain * error))
            }
            return .motors(left: speed - steer, right: speed + steer)
        }
        return .finished
    }
}
