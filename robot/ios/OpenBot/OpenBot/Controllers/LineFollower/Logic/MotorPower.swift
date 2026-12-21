import Foundation

/// Per-robot motor power: lifts weak wheel commands and limits strong ones.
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

    /// Motor power limits of one robot type, as shares of full power.
    struct Profile: Equatable {
        let minPower: Double
        let spinPower: Double
        let spinMaxPower: Double
        let maxPower: Double
    }

    static let defaultProfile = Profile(minPower: minPower, spinPower: spinPower, spinMaxPower: spinMaxPower, maxPower: 1)
    /// TT motors are fast: lower floor and gentler spin.
    static let tt = Profile(minPower: 0.2, spinPower: 0.3, spinMaxPower: 0.4, maxPower: 1)

    /// Profile for the robot type the board reports; unknown types use the default.
    static func forRobot(_ vehicleType: String?) -> Profile {
        vehicleType == "RTR_TT" || vehicleType == "RTR_TT2" ? tt : defaultProfile
    }

    /// Robot type from the board's `f` reply (`f<type>:...`); nil until it has answered.
    static func robotType(fromInfo info: String) -> String? {
        let text = info.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "f", let end = text.firstIndex(of: ":") else { return nil }
        let type = String(text[text.index(after: text.startIndex)..<end])
        return type.isEmpty ? nil : type
    }

    /// Extra spin power after spinning this long, up to full.
    static func spinRamp(_ spinMs: Int64, profile p: Profile = defaultProfile) -> Double {
        Swift.min(p.spinMaxPower - p.spinPower, spinRampPerS * Double(Swift.max(0, spinMs)) / 1000.0)
    }

    /// multiplier is the speed mode value (0-255); boost 0-1; spin uses the profile spin power.
    static func compensate(_ c: Control, multiplier: Int, boost: Double, spin: Bool,
                           profile p: Profile = defaultProfile) -> Control {
        let share = Double(multiplier) / 255.0
        if share <= 0 { return c }
        if spin {
            let command = Swift.min(1, Swift.min(1, p.spinPower + boost) / share)
            return Control(left: Float(LineMath.signum(Double(c.getLeft())) * command),
                           right: Float(LineMath.signum(Double(c.getRight())) * command))
        }
        let floor = Swift.min(1, (p.minPower + boost) / share)
        return Control(left: Float(lift(Double(c.getLeft()), floor)),
                       right: Float(lift(Double(c.getRight()), floor)))
    }

    /// Scales both wheels down together if the faster one would pass the profile's max power.
    static func limit(_ c: Control, multiplier: Int, profile p: Profile) -> Control {
        let share = Double(multiplier) / 255.0
        let peak = Double(Swift.max(abs(c.getLeft()), abs(c.getRight())))
        if share <= 0 || peak == 0 { return c }
        let allowed = p.maxPower / share
        if peak <= allowed { return c }
        let k = allowed / peak
        return Control(left: Float(Double(c.getLeft()) * k), right: Float(Double(c.getRight()) * k))
    }

    // Maps deadzone..1 onto floor..1; smaller values stop the wheel.
    static func lift(_ value: Double, _ floor: Double) -> Double {
        let a = Swift.min(1, abs(value))
        if a < deadzone { return 0 }
        let t = (a - deadzone) / (1 - deadzone)
        return LineMath.signum(value) * (floor + (1 - floor) * t)
    }
}
