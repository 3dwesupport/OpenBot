import Foundation

/// Lowers speed when processing is slow or late.
enum SpeedLimiter {
    static let fullSpeedFps = 20.0
    static let minScaleFps = 8.0
    static let minScale = 0.4
    /// Below this fps the robot must stop.
    static let stopFps = 5.0

    static let fullSpeedLatencyMs = 80.0
    static let minScaleLatencyMs = 250.0

    /// Speed share 0-1 from fps and latency (ms, 0 if unknown).
    static func scale(fps: Double, latencyMs: Double) -> Double {
        if fps < stopFps { return 0 }
        let fromFps = interpolate(fps, minScaleFps, fullSpeedFps)
        let fromLatency = latencyMs <= 0
            ? 1
            : 1 - interpolate(latencyMs, fullSpeedLatencyMs, minScaleLatencyMs)
        let fps01 = minScale + (1 - minScale) * fromFps
        let latency01 = minScale + (1 - minScale) * fromLatency
        return Swift.min(fps01, latency01)
    }

    /// 0 at low, 1 at high, linear between.
    private static func interpolate(_ value: Double, _ low: Double, _ high: Double) -> Double {
        Swift.max(0, Swift.min(1, (value - low) / (high - low)))
    }
}
