// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// `image.text_contrast`: darker strokes on gray and color pages, the
/// counterpart of ScanSnap Manager's "Increase text contrast".
///
/// A pixel belongs to a mark on paper when the page's closing (the local
/// maximum, then the local minimum of that, over a small window) is at the
/// paper's level there: the closing fills strokes thinner than the window
/// with the paper around them, while a larger area, such as a shaded box,
/// keeps its own tone to its rim. Such a pixel is darkened relative to
/// that local paper by a power curve, which leaves the paper
/// itself and pure black where they are. Photographs and large shaded or
/// tinted areas do not reach the paper's level within the window, so they
/// keep their tones, and so does text printed on them. Pixels within a few
/// percent of the local paper are left alone, so that the paper's grain is
/// not enhanced along with the text.
public enum TextContrast {
    /// The window's half width at 300 dpi: 1.2 mm, wider than a stroke of
    /// body text and of most headings.
    static let radiusAt300 = 7
    /// Darkening as a power of the share of the local paper: 0.5 of the
    /// paper becomes 0.25.
    static let power = 2.0
    /// The local maximum counts as paper from this share of the paper level
    /// (fully from `paperFull`).
    static let paperFrom = 0.84
    static let paperFull = 0.92
    /// Pixels darker than the local paper by less than this share are left
    /// alone, fully darkened from `darkFull`.
    static let darkFrom = 0.06
    static let darkFull = 0.12

    public struct Result: Sendable, Equatable {
        /// The share of the page's pixels that became darker by 8 levels
        /// or more.
        public var darkened: Double
    }

    /// `page` (gray or RGB) with its marks on paper darkened; `paper` is the
    /// paper's luminance on this page.
    public static func apply(_ page: RasterPage, paper: Double) -> (page: RasterPage, result: Result) {
        guard page.kind != .mono, page.width > 0, page.height > 0, paper > 0 else { return (page, Result(darkened: 0)) }
        let luminance = page.kind == .rgb ? page.toGray().pixels : page.pixels
        let radius = max(1, Int((Double(radiusAt300) * Double(page.resolution) / 300).rounded()))
        let local = closing(luminance, width: page.width, height: page.height, radius: radius)
        // The new luminance per old luminance and local maximum, as a table.
        var table = [UInt8](repeating: 0, count: 256 * 256)
        for m in 0..<256 {
            let paperWeight = ramp(Double(m) / paper, paperFrom, paperFull)
            for y in 0...m {
                guard paperWeight > 0, m > 0 else { table[m * 256 + y] = UInt8(y); continue }
                let share = Double(y) / Double(m)
                let weight = paperWeight * ramp(1 - share, darkFrom, darkFull)
                let target = Double(m) * pow(share, power)
                table[m * 256 + y] = UInt8((Double(y) + weight * (target - Double(y))).rounded())
            }
        }
        var pixels = page.pixels
        var darkened = 0
        let count = page.width * page.height
        luminance.withUnsafeBufferPointer { lum in
            local.withUnsafeBufferPointer { maxima in
                table.withUnsafeBufferPointer { curve in
                    pixels.withUnsafeMutableBufferPointer { out in
                        for i in 0..<count {
                            let y = Int(lum[i]), m = Int(maxima[i])
                            let new = Int(curve[m * 256 + y])
                            guard new != y else { continue }
                            if y - new >= 8 { darkened += 1 }
                            if page.kind == .gray {
                                out[i] = UInt8(new)
                            } else {
                                // The channels scale together, so the hue stays.
                                let scale = Double(new) / Double(y)
                                for c in 0..<3 {
                                    out[3 * i + c] = UInt8(min(255, (Double(out[3 * i + c]) * scale).rounded()))
                                }
                            }
                        }
                    }
                }
            }
        }
        let result = RasterPage(kind: page.kind, width: page.width, height: page.height, resolution: page.resolution,
                                pixels: pixels)
        return (result, Result(darkened: Double(darkened) / Double(count)))
    }

    /// 0 below `from`, 1 above `full`, linear between.
    static func ramp(_ value: Double, _ from: Double, _ full: Double) -> Double {
        min(1, max(0, (value - from) / (full - from)))
    }

    /// The minimum over the window of the maximum over the window.
    static func closing(_ values: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        let dilated = localMaximum(values, width: width, height: height, radius: radius)
        let inverted = localMaximum(dilated.map { 255 - $0 }, width: width, height: height, radius: radius)
        return inverted.map { 255 - $0 }
    }

    /// The maximum over a square window of half width `radius`, by van
    /// Herk and Gil-Werman's method in rows and then in columns: three
    /// comparisons per pixel and pass, whatever the window's size.
    static func localMaximum(_ values: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        var rows = [UInt8](repeating: 0, count: values.count)
        var line = [UInt8](repeating: 0, count: max(width, height))
        var out = [UInt8](repeating: 0, count: max(width, height))
        for y in 0..<height {
            for x in 0..<width { line[x] = values[y * width + x] }
            maximum1D(line, count: width, radius: radius, into: &out)
            for x in 0..<width { rows[y * width + x] = out[x] }
        }
        var result = [UInt8](repeating: 0, count: values.count)
        for x in 0..<width {
            for y in 0..<height { line[y] = rows[y * width + x] }
            maximum1D(line, count: height, radius: radius, into: &out)
            for y in 0..<height { result[y * width + x] = out[y] }
        }
        return result
    }

    /// The centered running maximum of the first `count` values of `input`
    /// over `2 * radius + 1` values, outside the array counting as 0.
    static func maximum1D(_ input: [UInt8], count n: Int, radius r: Int, into output: inout [UInt8]) {
        let k = 2 * r + 1
        // Padded by r on both sides, and up to a whole number of blocks.
        let padded = ((n + 2 * r + k - 1) / k) * k
        var a = [UInt8](repeating: 0, count: padded)
        for i in 0..<n { a[i + r] = input[i] }
        var g = [UInt8](repeating: 0, count: padded), h = [UInt8](repeating: 0, count: padded)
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
}
