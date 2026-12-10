import Foundation

/// Frame rate, processing time and frame-to-command latency; used on the processing queue only.
final class LineFollowerTiming {
    private static let window = 30

    private(set) var latencyMs = 0.0
    private var avgFrameIntervalMs = 0.0
    private var lastFrameMs: Int64 = 0
    private var recentProcessingMs: [Double] = []

    var fps: Double {
        avgFrameIntervalMs > 0 ? 1000.0 / avgFrameIntervalMs : 0
    }

    /// Notes a processed frame; returns the average processing time in ms.
    func recordFrame(startMs: Int64, endMs: Int64) -> Double {
        recentProcessingMs.append(Double(endMs - startMs))
        if recentProcessingMs.count > LineFollowerTiming.window { recentProcessingMs.removeFirst() }
        if lastFrameMs > 0 {
            let interval = Double(startMs - lastFrameMs)
            avgFrameIntervalMs = avgFrameIntervalMs <= 0 ? interval : 0.9 * avgFrameIntervalMs + 0.1 * interval
        }
        lastFrameMs = startMs
        return recentProcessingMs.reduce(0, +) / Double(recentProcessingMs.count)
    }

    /// Frame-to-command latency: camera delay (if known) plus processing.
    func recordLatency(cameraDelayMs: Double, processingMs: Double) {
        let camera = cameraDelayMs < 0 || cameraDelayMs > 1000 ? 0 : cameraDelayMs
        let total = camera + processingMs
        latencyMs = latencyMs <= 0 ? total : 0.8 * latencyMs + 0.2 * total
    }
}
