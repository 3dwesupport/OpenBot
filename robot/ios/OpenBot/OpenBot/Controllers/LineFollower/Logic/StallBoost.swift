import Foundation

/// Raises motor power step by step while driving but the picture is still.
final class StallBoost {
    /// Mean grey change per pixel below this means the picture is still.
    static let stillMotion = 1.5
    /// Picture still this long while driving = stuck.
    static let stallMs: Int64 = 300
    /// Extra power added per stuck frame.
    static let step = 0.05
    /// Most extra power.
    static let maxBoost = 0.4
    /// Extra power removed per moving frame.
    static let decay = 0.01

    private var stillSinceMs: Int64 = -1
    private(set) var boost = 0.0

    /// driving: wheels told to move; motion: NaN when unknown. Returns boost.
    @discardableResult
    func update(driving: Bool, motion: Double, nowMs: Int64) -> Double {
        if !driving || motion.isNaN {
            stillSinceMs = -1
            return boost
        }
        if motion >= StallBoost.stillMotion {
            stillSinceMs = -1
            boost = Swift.max(0, boost - StallBoost.decay)
            return boost
        }
        if stillSinceMs < 0 { stillSinceMs = nowMs }
        if nowMs - stillSinceMs >= StallBoost.stallMs {
            boost = Swift.min(StallBoost.maxBoost, boost + StallBoost.step)
        }
        return boost
    }

    func reset() {
        stillSinceMs = -1
        boost = 0
    }
}
