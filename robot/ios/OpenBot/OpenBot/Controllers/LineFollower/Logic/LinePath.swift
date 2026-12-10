import Foundation

/// Follows one connected line in the mask from the robot to its far end.
final class LinePath {
    /// Pixels are grouped in bands of this many steps to find the centre line.
    static let endBand = 3

    private var mask = [UInt8]()
    private var width = 0
    private var height = 0
    private var top = 0
    private var bottom = 0
    private var steps = [Int]()
    private var queue = [Int]()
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

    /// Mask pixels (non-zero = line), row by row.
    func set(_ mask: [UInt8], width: Int, height: Int, top: Int, bottom: Int) {
        self.mask = mask
        self.width = width
        self.height = height
        self.top = Swift.max(0, top)
        self.bottom = Swift.min(height, bottom)
        let size = width * height
        if steps.count != size {
            steps = [Int](repeating: 0, count: size)
            queue = [Int](repeating: 0, count: size)
        }
        clearResult()
    }

    /// Walks the line from the seed; false when the seed is not a line pixel.
    @discardableResult
    func trace(_ seedX: Int, _ seedY: Int, startX: Float? = nil, startY: Float? = nil) -> Bool {
        clearResult()
        if !isLinePixel(seedX, seedY) { return false }
        for i in 0..<steps.count { steps[i] = -1 }
        var head = 0
        var tail = 0
        let seed = seedY * width + seedX
        steps[seed] = 0
        queue[tail] = seed
        tail += 1
        var far = 0
        while head < tail {
            let p = queue[head]
            head += 1
            let x = p % width
            let y = p / width
            let next = steps[p] + 1
            for dy in -1...1 {
                for dx in -1...1 {
                    let nx = x + dx
                    let ny = y + dy
                    if (dx == 0 && dy == 0) || !isLinePixel(nx, ny) { continue }
                    let n = ny * width + nx
                    if steps[n] >= 0 { continue }
                    steps[n] = next
                    queue[tail] = n
                    tail += 1
                    if next > far { far = next }
                }
            }
        }
        // Centre line: mean position of the pixels in each distance band.
        let bins = far / LinePath.endBand + 1
        var sumX = [Double](repeating: 0, count: bins)
        var sumY = [Double](repeating: 0, count: bins)
        var count = [Int](repeating: 0, count: bins)
        for i in 0..<tail {
            let p = queue[i]
            let b = steps[p] / LinePath.endBand
            sumX[b] += Double(p % width)
            sumY[b] += Double(p / width)
            count[b] += 1
        }
        endX = Float(sumX[bins - 1] / Double(count[bins - 1]))
        endY = Float(sumY[bins - 1] / Double(count[bins - 1]))
        length = far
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
