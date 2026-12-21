import Foundation

/// Frame rate, processing time and frame-to-command latency; used on the processing queue only.
final class LineFollowerTiming {
    private static let window = 30

    private(set) var latencyMs = 0.0
    private var avgFrameIntervalMs = 0.0
    private var lastFrameMs: Int64 = 0

    var fps: Double {
        avgFrameIntervalMs > 0 ? 1000.0 / avgFrameIntervalMs : 0
    }

    /// Notes a processed frame for the frame rate.
    func recordFrame(startMs: Int64) {
        if lastFrameMs > 0 {
            let interval = Double(startMs - lastFrameMs)
            avgFrameIntervalMs = avgFrameIntervalMs <= 0 ? interval : 0.9 * avgFrameIntervalMs + 0.1 * interval
        }
        lastFrameMs = startMs
    }

    /// Frame-to-command latency: camera delay (if known) plus processing.
    func recordLatency(cameraDelayMs: Double, processingMs: Double) {
        let camera = cameraDelayMs < 0 || cameraDelayMs > 1000 ? 0 : cameraDelayMs
        let total = camera + processingMs
        latencyMs = latencyMs <= 0 ? total : 0.8 * latencyMs + 0.2 * total
    }
}
