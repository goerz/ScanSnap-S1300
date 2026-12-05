// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

/// Morphology on images and masks held row by row in flat arrays, with
/// square windows clipped at the border.
enum Morphology {
    /// The maximum over a square window of half width `radius`, by van
    /// Herk and Gil-Werman's method in rows and then in columns: three
    /// comparisons per pixel and pass, whatever the window's size.
    static func localMaximum<T: FixedWidthInteger & UnsignedInteger>(_ values: [T], width: Int, height: Int,
                                                                     radius: Int) -> [T] {
        var rows = [T](repeating: 0, count: values.count)
        var line = [T](repeating: 0, count: max(width, height))
        var out = [T](repeating: 0, count: max(width, height))
        for y in 0..<height {
            for x in 0..<width { line[x] = values[y * width + x] }
            maximum1D(line, count: width, radius: radius, into: &out)
            for x in 0..<width { rows[y * width + x] = out[x] }
        }
        var result = [T](repeating: 0, count: values.count)
        for x in 0..<width {
            for y in 0..<height { line[y] = rows[y * width + x] }
            maximum1D(line, count: height, radius: radius, into: &out)
            for y in 0..<height { result[y * width + x] = out[y] }
        }
        return result
    }

    /// The centered running maximum of the first `count` values of `input`
    /// over `2 * radius + 1` values, outside the array counting as 0 (for
    /// unsigned values, the same as leaving it out).
    static func maximum1D<T: FixedWidthInteger & UnsignedInteger>(_ input: [T], count n: Int, radius r: Int,
                                                                  into output: inout [T]) {
        let k = 2 * r + 1
        // Padded by r on both sides, and up to a whole number of blocks.
        let padded = ((n + 2 * r + k - 1) / k) * k
        var a = [T](repeating: 0, count: padded)
        for i in 0..<n { a[i + r] = input[i] }
        var g = [T](repeating: 0, count: padded), h = [T](repeating: 0, count: padded)
        var start = 0
        while start < padded {
            let end = start + k
            g[start] = a[start]
            for i in (start + 1)..<end { g[i] = max(g[i - 1], a[i]) }
            h[end - 1] = a[end - 1]
            for i in stride(from: end - 2, through: start, by: -1) { h[i] = max(h[i + 1], a[i]) }
            start = end
        }
        // The window of output i is a[i ... i + 2r] in padded coordinates.
        for i in 0..<n { output[i] = max(h[i], g[i + 2 * r]) }
    }

    /// Gray-level closing: the minimum over the window of the maximum over
    /// the window.
    static func closing(_ values: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        let dilated = localMaximum(values, width: width, height: height, radius: radius)
        let inverted = localMaximum(dilated.map { 255 - $0 }, width: width, height: height, radius: radius)
        return inverted.map { 255 - $0 }
    }

    /// Binary dilation with a square, separably.
    static func dilate(_ mask: [Bool], w: Int, h: Int, radius: Int) -> [Bool] {
        var rows = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            // A running window over each row.
            var count = 0
            for x in 0..<min(w, radius) where mask[y * w + x] { count += 1 }
            for x in 0..<w {
                if x + radius < w, mask[y * w + x + radius] { count += 1 }
                if x - radius - 1 >= 0, mask[y * w + x - radius - 1] { count -= 1 }
                rows[y * w + x] = count > 0
            }
        }
        var out = [Bool](repeating: false, count: w * h)
        for x in 0..<w {
            var count = 0
            for y in 0..<min(h, radius) where rows[y * w + x] { count += 1 }
            for y in 0..<h {
                if y + radius < h, rows[(y + radius) * w + x] { count += 1 }
                if y - radius - 1 >= 0, rows[(y - radius - 1) * w + x] { count -= 1 }
                out[y * w + x] = count > 0
            }
        }
        return out
    }

    /// Binary closing with a square: bridges gaps up to `2 * radius` wide.
    static func close(_ mask: [Bool], w: Int, h: Int, radius: Int) -> [Bool] {
        dilate(dilate(mask, w: w, h: h, radius: radius).map { !$0 }, w: w, h: h, radius: radius).map { !$0 }
    }
}
