import Foundation

/// Lifts wheel commands so motors still turn after the speed multiplier.
enum MotorPower {
    /// Least motor power (share of full) that still turns the wheels.
    static let minPower = 0.5
    /// Commands below this mean the wheel stays still.
    static let deadzone = 0.1
    /// Real motor power when spinning on the spot, in every speed mode.
    static let spinPower = 0.65
    /// Spin power added per second while the line is not found.
    static let spinRampPerS = 0.15
    /// Spin power limit, so the camera can still see the line.
    static let spinMaxPower = 0.85

    /// Extra spin power after spinning this long, up to full.
    static func spinRamp(_ spinMs: Int64) -> Double {
        Swift.min(spinMaxPower - spinPower, spinRampPerS * Double(Swift.max(0, spinMs)) / 1000.0)
    }

    /// multiplier is the speed mode value (0-255); boost 0-1; spin uses spinPower.
    static func compensate(_ c: Control, multiplier: Int, boost: Double, spin: Bool) -> Control {
        let share = Double(multiplier) / 255.0
        if share <= 0 { return c }
        if spin {
            let command = Swift.min(1, Swift.min(1, spinPower + boost) / share)
            return Control(left: Float(LineMath.signum(Double(c.getLeft())) * command),
                           right: Float(LineMath.signum(Double(c.getRight())) * command))
        }
        let floor = Swift.min(1, (minPower + boost) / share)
        return Control(left: Float(lift(Double(c.getLeft()), floor)),
                       right: Float(lift(Double(c.getRight()), floor)))
    }

    // Maps deadzone..1 onto floor..1; smaller values stop the wheel.
    static func lift(_ value: Double, _ floor: Double) -> Double {
        let a = Swift.min(1, abs(value))
        if a < deadzone { return 0 }
        let t = (a - deadzone) / (1 - deadzone)
        return LineMath.signum(value) * (floor + (1 - floor) * t)
    }
}
