// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

/// `output.color_resolution`: gray and color pages stored at a lower
/// resolution than they were scanned at.
extension RasterPage {
    /// The page at `resolution`, each pixel a weighted average of the
    /// source pixels around it, so that a fine pattern such as a printed
    /// halftone screen becomes its mean tone instead of a moiré. Mono pages,
    /// and pages already at or below `resolution`, are returned as they are.
    /// The size in pixels is rounded, so the size in inches may differ from
    /// the original's by part of a pixel.
    public func reduced(to resolution: Int) -> RasterPage {
        guard kind != .mono, resolution > 0, resolution < self.resolution else { return self }
        let scale = Double(resolution) / Double(self.resolution)
        let newWidth = max(1, Int((Double(width) * scale).rounded()))
        let newHeight = max(1, Int((Double(height) * scale).rounded()))
        let rows = Self.reductionWeights(from: height, to: newHeight)
        let channels = components
        // The weights across, flattened: for output column x, entries
        // starts[x]..<starts[x + 1] of `offsets` (into a source row) and
        // `weights`.
        var starts = [0], offsets: [Int] = [], weights: [Float] = []
        for column in Self.reductionWeights(from: width, to: newWidth) {
            for (index, weight) in column {
                offsets.append(index * channels)
                weights.append(weight)
            }
            starts.append(offsets.count)
        }
        var out = [UInt8](repeating: 0, count: newWidth * newHeight * channels)
        // The weighted sum of the source rows of one output row, each
        // reduced across.
        var sum = [Float](repeating: 0, count: newWidth * channels)
        pixels.withUnsafeBufferPointer { source in
            out.withUnsafeMutableBufferPointer { target in
                sum.withUnsafeMutableBufferPointer { sum in
                    for (y, rowWeights) in rows.enumerated() {
                        for i in 0..<sum.count { sum[i] = 0 }
                        for (sourceRow, rowWeight) in rowWeights {
                            let row = source.baseAddress! + sourceRow * width * channels
                            for x in 0..<newWidth {
                                for c in 0..<channels {
                                    var value: Float = 0
                                    for k in starts[x]..<starts[x + 1] {
                                        value += weights[k] * Float(row[offsets[k] + c])
                                    }
                                    sum[x * channels + c] += rowWeight * value
                                }
                            }
                        }
                        let base = y * newWidth * channels
                        for i in 0..<sum.count { target[base + i] = UInt8(min(255, max(0, sum[i].rounded()))) }
                    }
                }
            }
        }
        return RasterPage(kind: kind, width: newWidth, height: newHeight, resolution: resolution, pixels: out)
    }

    /// For each of `count` output pixels along one axis, the source pixels
    /// of `sourceCount` it averages and their weights, which add up to 1.
    /// The weights follow a triangle that peaks at the output pixel's
    /// center and reaches zero at its neighbors' centers, integrated over
    /// each source pixel: the bilinear reduction of image editors. A plain
    /// average over the output pixel's own area leaves a line screen of two
    /// source pixels at a third of its contrast; the triangle leaves a
    /// tenth.
    static func reductionWeights(from sourceCount: Int, to count: Int) -> [[(index: Int, weight: Float)]] {
        let step = Double(sourceCount) / Double(count)
        // The integral of the triangle of height 1 and half width 1, from -1
        // to `t`.
        func area(_ t: Double) -> Double {
            if t <= -1 { return 0 }
            if t <= 0 { return (t + 1) * (t + 1) / 2 }
            if t < 1 { return 1 - (1 - t) * (1 - t) / 2 }
            return 1
        }
        return (0..<count).map { o in
            let center = (Double(o) + 0.5) * step
            let first = max(0, Int((center - step).rounded(.down)))
            let last = min(sourceCount - 1, Int((center + step).rounded(.up)))
            var weights: [(index: Int, weight: Float)] = []
            var total = 0.0
            for k in first...last {
                let w = area((Double(k + 1) - center) / step) - area((Double(k) - center) / step)
                if w > 1e-9 {
                    weights.append((k, Float(w)))
                    total += w
                }
            }
            return weights.map { ($0.index, $0.weight / Float(total)) }
        }
    }
}
