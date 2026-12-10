import Foundation

/// Helpers that match Java's Math behaviour used by the Android line follower.
enum LineMath {
    /// NaN stays NaN.
    static func clamp(_ value: Double, _ min: Double, _ max: Double) -> Double {
        if value.isNaN { return value }
        return Swift.max(min, Swift.min(max, value))
    }

    /// -1, 0 or 1; zero and NaN are returned unchanged.
    static func signum(_ value: Double) -> Double {
        value > 0 ? 1 : (value < 0 ? -1 : value)
    }

    /// Rounds half up, like Math.round.
    static func round(_ value: Double) -> Int {
        Int((value + 0.5).rounded(.down))
    }

    static func round(_ value: Float) -> Int {
        Int((value + 0.5).rounded(.down))
    }

    /// Truncates and saturates to the Int32 range, NaN gives 0, like a Java int cast.
    static func toInt(_ value: Double) -> Int {
        if value.isNaN { return 0 }
        return Int(Swift.max(Double(Int32.min), Swift.min(Double(Int32.max), value)).rounded(.towardZero))
    }

    static func toRadians(_ degrees: Double) -> Double {
        degrees / 180.0 * Double.pi
    }

    static func toDegrees(_ radians: Double) -> Double {
        radians * 180.0 / Double.pi
    }
}
