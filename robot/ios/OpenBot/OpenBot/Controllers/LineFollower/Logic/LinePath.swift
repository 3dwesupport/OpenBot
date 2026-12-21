import Foundation

/// Follows one connected line in the mask from the robot to its far end.
final class LinePath {
    /// Pixels are grouped in bands of this many steps to find the centre line.
    static let endBand = 3

    private var width = 0
    private var height = 0
    private var top = 0
    private var bottom = 0
    // Raw buffers, not arrays: the per-pixel loops stay fast in Debug builds too.
    private var capacity = 0
    private var mask = UnsafeMutablePointer<UInt8>.allocate(capacity: 0)
    private var steps = UnsafeMutablePointer<Int32>.allocate(capacity: 0)
    private var queue = UnsafeMutablePointer<Int32>.allocate(capacity: 0)
    private(set) var isTraced = false
    /// End point in image pixels; NaN when nothing was traced.
    private(set) var endX = Float.nan
    private(set) var endY = Float.nan
    /// Point where the line bends most; NaN when nothing was traced.
    private(set) var cornerX = Float.nan
    private(set) var cornerY = Float.nan
    /// Corner distance (px) from the start-to-end chord; 0 = straight.
    private(set) var cornerOffset = 0.0
    /// Steps from start to end point along the line.
    private(set) var length = 0

    deinit {
        mask.deallocate()
        steps.deallocate()
        queue.deallocate()
    }

    /// Mask pixels (non-zero = line), row by row.
    func set(_ mask: [UInt8], width: Int, height: Int, top: Int, bottom: Int) {
        mask.withUnsafeBufferPointer { set($0, width: width, height: height, top: top, bottom: bottom) }
    }

    /// Same, from raw mask pixels; the pixels are copied.
    func set(_ mask: UnsafeBufferPointer<UInt8>, width: Int, height: Int, top: Int, bottom: Int) {
        let size = width * height
        reserve(size)
        if let source = mask.baseAddress { self.mask.update(from: source, count: Swift.min(size, mask.count)) }
        if mask.count < size { (self.mask + mask.count).update(repeating: 0, count: size - mask.count) }
        self.width = width
        self.height = height
        self.top = Swift.max(0, top)
        self.bottom = Swift.min(height, bottom)
        clearResult()
    }

    private func reserve(_ size: Int) {
        if size <= capacity { return }
        mask.deallocate()
        steps.deallocate()
        queue.deallocate()
        capacity = size
        mask = .allocate(capacity: size)
        steps = .allocate(capacity: size)
        queue = .allocate(capacity: size)
    }

    /// Walks the line from the seed; false when the seed is not a line pixel.
    @discardableResult
    func trace(_ seedX: Int, _ seedY: Int, startX: Float? = nil, startY: Float? = nil) -> Bool {
        clearResult()
        if !isLinePixel(seedX, seedY) { return false }
        steps.update(repeating: -1, count: width * height)
        var head = 0
        var tail = 0
        let seed = seedY * width + seedX
        steps[seed] = 0
        queue[tail] = Int32(seed)
        tail += 1
        var far: Int32 = 0
        while head < tail {
            let p = Int(queue[head])
            head += 1
            let x = p % width
            let y = p / width
            let next = steps[p] + 1
            // Neighbours in the same order as before: row above, own row, row below.
            var ny = y - 1
            while ny <= y + 1 {
                var nx = x - 1
                while nx <= x + 1 {
                    if (nx != x || ny != y) && nx >= 0 && nx < width && ny >= top && ny < bottom {
                        let n = ny * width + nx
                        if mask[n] != 0 && steps[n] < 0 {
                            steps[n] = next
                            queue[tail] = Int32(n)
                            tail += 1
                            if next > far { far = next }
                        }
                    }
                    nx += 1
                }
                ny += 1
            }
        }
        // Centre line: mean position of the pixels in each distance band.
        let bins = Int(far) / LinePath.endBand + 1
        var sumX = [Double](repeating: 0, count: bins)
        var sumY = [Double](repeating: 0, count: bins)
        var count = [Int](repeating: 0, count: bins)
        sumX.withUnsafeMutableBufferPointer { sx in
            sumY.withUnsafeMutableBufferPointer { sy in
                count.withUnsafeMutableBufferPointer { cn in
                    var i = 0
                    while i < tail {
                        let p = Int(queue[i])
                        let b = Int(steps[p]) / LinePath.endBand
                        sx[b] += Double(p % width)
                        sy[b] += Double(p / width)
                        cn[b] += 1
                        i += 1
                    }
                }
            }
        }
        endX = Float(sumX[bins - 1] / Double(count[bins - 1]))
        endY = Float(sumY[bins - 1] / Double(count[bins - 1]))
        length = Int(far)
        findCorner(startX: startX ?? Float(seedX), startY: startY ?? Float(seedY),
                   sumX: sumX, sumY: sumY, count: count)
        isTraced = true
        return true
    }

    func contains(_ x: Int, _ y: Int) -> Bool {
        if !isTraced || x < 0 || y < 0 || x >= width || y >= height { return false }
        return steps[y * width + x] >= 0
    }

    // Corner: the centre line point farthest from the start-to-end chord.
    private func findCorner(startX: Float, startY: Float, sumX: [Double], sumY: [Double], count: [Int]) {
        let dx = Double(endX - startX)
        let dy = Double(endY - startY)
        let chord = hypot(dx, dy)
        if chord < 1 { return }
        var best = -1.0
        for b in 0..<count.count {
            if count[b] == 0 { continue }
            let x = sumX[b] / Double(count[b])
            let y = sumY[b] / Double(count[b])
            let off = abs((x - Double(startX)) * dy - (y - Double(startY)) * dx) / chord
            if off > best {
                best = off
                cornerX = Float(x)
                cornerY = Float(y)
            }
        }
        cornerOffset = best
    }

    private func clearResult() {
        isTraced = false
        endX = .nan
        endY = .nan
        cornerX = .nan
        cornerY = .nan
        cornerOffset = 0
        length = 0
    }

    private func isLinePixel(_ x: Int, _ y: Int) -> Bool {
        if x < 0 || x >= width || y < top || y >= bottom { return false }
        return mask[y * width + x] != 0
    }
}
