import Foundation

/// Turns a 32-bit camera frame into a line mask (255 = line). Not thread safe.
final class LineDetector {
    enum PixelOrder {
        case bgra
        case rgba
    }

    /// Blobs wider than this share of the image are not a line.
    static let maxBlobWidth = 0.6
    /// Minimum share of its bounding box a blob must fill.
    static let minFill = 0.15

    private static let hsvShift: Int32 = 12
    private static let hueCount = 180

    private(set) var width = 0
    private(set) var height = 0

    // Buffers are reused every frame and only grow.
    private var capacity = 0
    private var mask = UnsafeMutablePointer<UInt8>.allocate(capacity: 0)
    private var scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 0)
    private var blurRows = UnsafeMutablePointer<UInt16>.allocate(capacity: 0)
    private var blurredRow = UnsafeMutablePointer<UInt8>.allocate(capacity: 0)
    private var visited = UnsafeMutablePointer<UInt8>.allocate(capacity: 0)
    private var stack = UnsafeMutablePointer<Int32>.allocate(capacity: 0)
    private var edgeRow = UnsafeMutablePointer<UInt8>.allocate(capacity: 0)

    private let saturationDivisor = UnsafeMutablePointer<Int32>.allocate(capacity: 256)
    private let hueDivisor = UnsafeMutablePointer<Int32>.allocate(capacity: 256)
    // 255 where the channel value is inside the range, else 0.
    private let hueInRange = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
    private let saturationInRange = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
    private let valueInRange = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)

    private var range = ColorPreset.black.range!

    init() {
        let scale = Double(1 << LineDetector.hsvShift)
        for i in 0..<256 {
            saturationDivisor[i] = i == 0 ? 0 : Int32((255.0 * scale / Double(i)).rounded())
            hueDivisor[i] = i == 0 ? 0 : Int32((Double(LineDetector.hueCount) * scale / (6.0 * Double(i))).rounded())
        }
        updateBounds()
    }

    deinit {
        mask.deallocate()
        scratch.deallocate()
        blurRows.deallocate()
        blurredRow.deallocate()
        visited.deallocate()
        stack.deallocate()
        edgeRow.deallocate()
        saturationDivisor.deallocate()
        hueDivisor.deallocate()
        hueInRange.deallocate()
        saturationInRange.deallocate()
        valueInRange.deallocate()
    }

    func setRange(_ range: HsvRange) {
        self.range = range
        updateBounds()
    }

    /// Internal mask, width * height bytes; valid until the next detect.
    @discardableResult
    func detect(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
                order: PixelOrder = .bgra) -> UnsafeBufferPointer<UInt8> {
        guard width >= 3, height >= 3 else {
            self.width = 0
            self.height = 0
            return maskPixels
        }
        reserve(width, height)
        self.width = width
        self.height = height
        blurHorizontally(pixels, bytesPerRow, order)
        blurVerticallyAndThreshold()
        // Open then close with a 3x3 ellipse, which OpenCV makes a cross.
        morph(mask, scratch, erode: true)
        morph(scratch, mask, erode: false)
        morph(mask, scratch, erode: false)
        morph(scratch, mask, erode: true)
        return maskPixels
    }

    var maskPixels: UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: mask, count: width * height)
    }

    /// Share of mask pixels marked as line, 0-1.
    func coverage() -> Double {
        let total = width * height
        if total == 0 { return 0 }
        var lit = 0
        for i in 0..<total where mask[i] != 0 { lit += 1 }
        return Double(lit) / Double(total)
    }

    /// Finds line blobs per ROI, skipping small, wide or hollow ones.
    /// Blobs are 8-connected components of the ROI band, the equivalent of OpenCV's external
    /// contours. Area is the pixel count; OpenCV's polygon area is slightly smaller.
    func findCandidates(roiTop: [Int], roiBottom: [Int], minArea: Double, out: LineCandidates) {
        out.clear(width, height)
        let maxWidth = LineDetector.maxBlobWidth * Double(width)
        for roi in 0..<LineCandidates.roiCount {
            let top = max(0, roiTop[roi])
            let bottom = min(height, roiBottom[roi])
            if bottom - top < 2 { continue }
            memset(visited + top * width, 0, (bottom - top) * width)
            for y in top..<bottom {
                for x in 0..<width {
                    let i = y * width + x
                    if mask[i] == 0 || visited[i] != 0 { continue }
                    let blob = fill(x, y, top, bottom)
                    let boxWidth = blob.maxX - blob.minX + 1
                    let boxHeight = blob.maxY - blob.minY + 1
                    let area = Double(blob.count)
                    let solid = area >= LineDetector.minFill * Double(boxWidth * boxHeight)
                    if area >= minArea && Double(boxWidth) <= maxWidth && solid {
                        let cx = Float(Double(blob.sumX) / area)
                        let cy = Float(Double(blob.sumY) / area) + Float(top)
                        // First scan pixel lies on the blob, like OpenCV's first contour point.
                        out.add(roi, cx, cy, Float(area), Float(boxWidth), seedX: x, seedY: y)
                    }
                }
            }
        }
    }

    private struct Blob {
        var count = 0
        var sumX = 0
        var sumY = 0
        var minX = Int.max
        var maxX = Int.min
        var minY = Int.max
        var maxY = Int.min
    }

    /// Flood fills the 8-connected blob at (x0, y0); y is relative to the band top.
    private func fill(_ x0: Int, _ y0: Int, _ top: Int, _ bottom: Int) -> Blob {
        var blob = Blob()
        var size = 0
        let start = y0 * width + x0
        visited[start] = 1
        stack[size] = Int32(start)
        size += 1
        while size > 0 {
            size -= 1
            let i = Int(stack[size])
            let x = i % width
            let y = i / width
            blob.count += 1
            blob.sumX += x
            blob.sumY += y - top
            blob.minX = min(blob.minX, x)
            blob.maxX = max(blob.maxX, x)
            blob.minY = min(blob.minY, y)
            blob.maxY = max(blob.maxY, y)
            for ny in max(top, y - 1)...min(bottom - 1, y + 1) {
                for nx in max(0, x - 1)...min(width - 1, x + 1) {
                    let n = ny * width + nx
                    if mask[n] != 0 && visited[n] == 0 {
                        visited[n] = 1
                        stack[size] = Int32(n)
                        size += 1
                    }
                }
            }
        }
        return blob
    }

    private func reserve(_ width: Int, _ height: Int) {
        let needed = width * height
        if needed <= capacity { return }
        mask.deallocate()
        scratch.deallocate()
        blurRows.deallocate()
        blurredRow.deallocate()
        visited.deallocate()
        stack.deallocate()
        edgeRow.deallocate()
        capacity = needed
        mask = .allocate(capacity: needed)
        scratch = .allocate(capacity: needed)
        blurRows = .allocate(capacity: needed * 3)
        blurredRow = .allocate(capacity: needed)
        visited = .allocate(capacity: needed)
        stack = .allocate(capacity: needed)
        edgeRow = .allocate(capacity: needed)
    }

    @inline(__always)
    private func reflect(_ i: Int, _ n: Int) -> Int {
        i < 0 ? -i : (i >= n ? 2 * n - 2 - i : i)
    }

    /// Horizontal pass of the 5x5 Gaussian ([1 4 6 4 1] / 16, as OpenCV uses for ksize 5 and sigma 0).
    /// Output is interleaved RGB scaled by 16.
    private func blurHorizontally(_ pixels: UnsafePointer<UInt8>, _ bytesPerRow: Int, _ order: PixelOrder) {
        let rOffset = order == .bgra ? 2 : 0
        let bOffset = order == .bgra ? 0 : 2
        let w = width
        for y in 0..<height {
            let src = pixels + y * bytesPerRow
            let dst = blurRows + y * w * 3
            for x in 0..<w {
                let x0 = reflect(x - 2, w) * 4
                let x1 = reflect(x - 1, w) * 4
                let x2 = x * 4
                let x3 = reflect(x + 1, w) * 4
                let x4 = reflect(x + 2, w) * 4
                let o = x * 3
                dst[o] = hSum(src, rOffset, x0, x1, x2, x3, x4)
                dst[o + 1] = hSum(src, 1, x0, x1, x2, x3, x4)
                dst[o + 2] = hSum(src, bOffset, x0, x1, x2, x3, x4)
            }
        }
    }

    @inline(__always)
    private func hSum(_ src: UnsafePointer<UInt8>, _ c: Int, _ x0: Int, _ x1: Int, _ x2: Int,
                      _ x3: Int, _ x4: Int) -> UInt16 {
        let edges = UInt16(src[x0 + c]) &+ UInt16(src[x4 + c])
        let inner = UInt16(src[x1 + c]) &+ UInt16(src[x3 + c])
        return edges &* 16 &+ inner &* 64 &+ UInt16(src[x2 + c]) &* 96
    }

    /// Vertical pass, then OpenCV-style RGB to HSV and inRange per row.
    private func blurVerticallyAndThreshold() {
        let w = width
        let rowSize = w * 3
        let sDiv = saturationDivisor
        let hDiv = hueDivisor
        let shift = LineDetector.hsvShift
        let round = Int32(1) << (shift - 1)
        let hueCount = Int32(LineDetector.hueCount)
        for y in 0..<height {
            let r0 = blurRows + reflect(y - 2, height) * rowSize
            let r1 = blurRows + reflect(y - 1, height) * rowSize
            let r2 = blurRows + y * rowSize
            let r3 = blurRows + reflect(y + 1, height) * rowSize
            let r4 = blurRows + reflect(y + 2, height) * rowSize
            for i in 0..<rowSize {
                let edges = UInt32(r0[i]) &+ UInt32(r4[i])
                let inner = UInt32(r1[i]) &+ UInt32(r3[i])
                let sum = edges &* 16 &+ inner &* 64 &+ UInt32(r2[i]) &* 96
                blurredRow[i] = UInt8(truncatingIfNeeded: (sum &+ 32768) >> 16)
            }
            let out = mask + y * w
            for x in 0..<w {
                let r = Int32(blurredRow[x * 3])
                let g = Int32(blurredRow[x * 3 + 1])
                let b = Int32(blurredRow[x * 3 + 2])
                let v = max(r, max(g, b))
                let diff = v - min(r, min(g, b))
                let s = (diff * sDiv[Int(v)] + round) >> shift
                var h: Int32
                if v == r {
                    h = g - b
                } else if v == g {
                    h = b - r + 2 * diff
                } else {
                    h = r - g + 4 * diff
                }
                h = (h * hDiv[Int(diff)] + round) >> shift
                if h < 0 { h += hueCount }
                out[x] = hueInRange[Int(h)] & saturationInRange[Int(s)] & valueInRange[Int(v)]
            }
        }
    }

    /// 3x3 cross erode or dilate of a 0/255 image; outside pixels never change the result.
    private func morph(_ src: UnsafeMutablePointer<UInt8>, _ dst: UnsafeMutablePointer<UInt8>, erode: Bool) {
        let w = width
        memset(edgeRow, erode ? 255 : 0, w)
        for y in 0..<height {
            let up = y > 0 ? UnsafePointer(src + (y - 1) * w) : UnsafePointer(edgeRow)
            let row = UnsafePointer(src + y * w)
            let down = y < height - 1 ? UnsafePointer(src + (y + 1) * w) : UnsafePointer(edgeRow)
            let out = dst + y * w
            if erode {
                out[0] = row[0] & row[1] & up[0] & down[0]
                for x in 1..<(w - 1) { out[x] = row[x] & row[x - 1] & row[x + 1] & up[x] & down[x] }
                out[w - 1] = row[w - 1] & row[w - 2] & up[w - 1] & down[w - 1]
            } else {
                out[0] = row[0] | row[1] | up[0] | down[0]
                for x in 1..<(w - 1) { out[x] = row[x] | row[x - 1] | row[x + 1] | up[x] | down[x] }
                out[w - 1] = row[w - 1] | row[w - 2] | up[w - 1] | down[w - 1]
            }
        }
    }

    private func updateBounds() {
        let lowerA = range.lowerA()
        let upperA = range.upperA()
        let lowerB = range.lowerB()
        let upperB = range.upperB()
        for i in 0..<256 {
            let value = Double(i)
            var hue = value >= lowerA[0] && value <= upperA[0]
            if range.wrapsHue { hue = hue || (value >= lowerB[0] && value <= upperB[0]) }
            hueInRange[i] = hue ? 255 : 0
            saturationInRange[i] = value >= lowerA[1] && value <= upperA[1] ? 255 : 0
            valueInRange[i] = value >= lowerA[2] && value <= upperA[2] ? 255 : 0
        }
    }
}
