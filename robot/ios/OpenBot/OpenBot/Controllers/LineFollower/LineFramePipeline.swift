import Accelerate
import CoreVideo
import UIKit

/// Camera picture to tracking result: scales the frame, finds the line and follows it.
final class LineFramePipeline {
    struct Frame {
        let result: LineTrackingResult
        /// Mean grey change per pixel against the last frame; NaN on the first.
        let motion: Double
        let coverage: Double
        let width: Int
        let height: Int
        let roiTop: [Int]
        let roiBottom: [Int]
        let mask: UIImage?
    }

    // Portrait order; landscape swaps it.
    private static let longSide = 320
    private static let shortSide = 180
    private static let tiltRebuildDeg = 2.0
    // The line is traced up to this share of the picture height.
    private static let lookAheadTop = 0.2

    private let lock = NSLock()
    private var pendingSettings: LineFollowerSettings?
    private var resetRequested = false

    private let detector = LineDetector()
    private let candidates = LineCandidates()
    private let tracker = LineTracker()
    private let linePath = LinePath()
    private let motion = PictureMotion()
    private var activeSettings = LineFollowerSettings()
    private var scaled: [UInt8] = []
    private var maskBytes: [UInt8] = []
    private var width = 0
    private var height = 0
    private var birdsEye: BirdsEyeMapper?
    private var birdsEyeTiltDeg = 0.0

    /// Frame rate limit of the settings in use; processing queue only.
    var maxFps: Int {
        activeSettings.maxFps
    }

    /// Settings for the next frame; any thread.
    func apply(_ settings: LineFollowerSettings) {
        lock.lock()
        pendingSettings = settings
        lock.unlock()
    }

    /// Forgets the line followed so far; any thread.
    func requestTrackerReset() {
        lock.lock()
        resetRequested = true
        lock.unlock()
    }

    func process(_ pixelBuffer: CVPixelBuffer, tiltDeg: Double, nowMs: Int64, includeMask: Bool) -> Frame? {
        guard scale(pixelBuffer) else { return nil }
        let motionValue = motion.update(scaled, width: width, height: height)
        takePending()
        scaled.withUnsafeBufferPointer { pixels in
            detector.detect(pixels.baseAddress!, width: width, height: height, bytesPerRow: width * 4, order: .bgra)
        }
        updateBirdsEye(tiltDeg)
        let rows = activeSettings.roiRows(imageHeight: height)
        detector.findCandidates(roiTop: rows.top, roiBottom: rows.bottom, minArea: Double(activeSettings.minContourArea), out: candidates)
        copyMask()
        linePath.set(maskBytes, width: width, height: height, top: Int(LineFramePipeline.lookAheadTop * Double(height)), bottom: rows.bottom[0])
        let result = tracker.update(candidates, path: linePath, mapper: birdsEye!, timestampMs: nowMs)
        return Frame(result: result, motion: motionValue, coverage: detector.coverage(), width: width, height: height,
                     roiTop: rows.top, roiBottom: rows.bottom, mask: includeMask ? maskImage() : nil)
    }

    // Takes the picture down to the analysis size.
    private func scale(_ source: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(source, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(source) else { return false }
        let sourceWidth = CVPixelBufferGetWidth(source)
        let sourceHeight = CVPixelBufferGetHeight(source)
        let portrait = sourceHeight > sourceWidth
        let newWidth = portrait ? LineFramePipeline.shortSide : LineFramePipeline.longSide
        let newHeight = portrait ? LineFramePipeline.longSide : LineFramePipeline.shortSide
        if newWidth != width || newHeight != height {
            width = newWidth
            height = newHeight
            birdsEye = nil
            tracker.reset()
            scaled = [UInt8](repeating: 0, count: width * height * 4)
        }
        var from = vImage_Buffer(data: base, height: vImagePixelCount(sourceHeight), width: vImagePixelCount(sourceWidth),
                                 rowBytes: CVPixelBufferGetBytesPerRow(source))
        let size = (width: vImagePixelCount(width), height: vImagePixelCount(height), rowBytes: width * 4)
        let status = scaled.withUnsafeMutableBytes { bytes -> vImage_Error in
            var to = vImage_Buffer(data: bytes.baseAddress, height: size.height, width: size.width, rowBytes: size.rowBytes)
            // Default resampling: the picture is shrunk about 3x and blurred anyway.
            return vImageScale_ARGB8888(&from, &to, nil, vImage_Flags(kvImageNoFlags))
        }
        return status == kvImageNoError
    }

    private func takePending() {
        lock.lock()
        let settings = pendingSettings
        pendingSettings = nil
        let reset = resetRequested
        resetRequested = false
        lock.unlock()
        if let settings = settings {
            activeSettings = settings
            detector.setRange(settings.activeRange())
        }
        if reset { tracker.reset() }
    }

    // Floor mapping follows the tilt; rebuilt only after a big change.
    private func updateBirdsEye(_ tiltDeg: Double) {
        if birdsEye != nil && abs(tiltDeg - birdsEyeTiltDeg) < LineFramePipeline.tiltRebuildDeg { return }
        birdsEye = BirdsEyeMapper(imageWidth: width, imageHeight: height, hfovDeg: BirdsEyeMapper.defaultHfovDeg, tiltDownDeg: tiltDeg)
        birdsEyeTiltDeg = tiltDeg
    }

    private func copyMask() {
        let pixels = detector.maskPixels
        if maskBytes.count != pixels.count { maskBytes = [UInt8](repeating: 0, count: pixels.count) }
        maskBytes.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(pixels)) }
    }

    private func maskImage() -> UIImage? {
        guard let provider = CGDataProvider(data: Data(maskBytes) as CFData) else { return nil }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        return image.map { UIImage(cgImage: $0) }
    }
}

/// Mean grey change per pixel between two small copies of the picture.
private final class PictureMotion {
    private static let block = 4

    private var last: [UInt8] = []
    private var current: [UInt8] = []

    /// Returns NaN on the first picture or after a size change.
    func update(_ bgra: [UInt8], width: Int, height: Int) -> Double {
        let size = (width: width / PictureMotion.block, height: height / PictureMotion.block)
        let count = size.width * size.height
        if current.count != count {
            current = [UInt8](repeating: 0, count: count)
            last = []
        }
        bgra.withUnsafeBufferPointer { pixels in
            current.withUnsafeMutableBufferPointer { out in
                PictureMotion.shrink(pixels.baseAddress!, width: width, blocksWide: size.width,
                                     blocksHigh: size.height, into: out.baseAddress!)
            }
        }
        var motion = Double.nan
        if last.count == current.count {
            var sum = 0
            current.withUnsafeBufferPointer { now in
                last.withUnsafeBufferPointer { before in
                    var i = 0
                    while i < count {
                        let d = Int(now[i]) - Int(before[i])
                        sum += d < 0 ? -d : d
                        i += 1
                    }
                }
            }
            motion = Double(sum) / Double(count)
        }
        swap(&last, &current)
        if current.count != count { current = [UInt8](repeating: 0, count: count) }
        return motion
    }

    // Grey value of each block of pixels, averaged. While loops on raw pointers stay fast in Debug builds.
    private static func shrink(_ bgra: UnsafePointer<UInt8>, width: Int, blocksWide: Int, blocksHigh: Int,
                               into out: UnsafeMutablePointer<UInt8>) {
        var y = 0
        while y < blocksHigh {
            var x = 0
            while x < blocksWide {
                var sum = 0
                var by = 0
                while by < block {
                    var index = ((y * block + by) * width + x * block) * 4
                    var bx = 0
                    while bx < block {
                        sum += (29 * Int(bgra[index]) + 150 * Int(bgra[index + 1]) + 77 * Int(bgra[index + 2])) >> 8
                        index += 4
                        bx += 1
                    }
                    by += 1
                }
                out[y * blocksWide + x] = UInt8(sum / (block * block))
                x += 1
            }
            y += 1
        }
    }
}
