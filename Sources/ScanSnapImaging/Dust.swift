// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// `image.dust`: specks of dust and lint on photo prints, found and painted
/// over (Docs/processing.md, "Cleanup").
///
/// Features smaller than a structuring element stand out in the morphological
/// residues: the black-hat (the closing less the page) for dark specks, the
/// top-hat (the page less its opening) for light ones. A speck is a
/// component of the residue of 4 to 40 pixels (at 300 dpi), at least 48
/// levels deep, on smooth surroundings (sky, skin, paper), with no other
/// feature within 1 mm. Grain, punctuation, and the highlights of textured
/// areas are small too, but fail one of these tests. On the ads of the
/// test scans, 0 to 3 specks per side remain, each a dot on a flat area.
/// Specks are
/// filled from their rim inward, each pixel taking the mean of its known
/// neighbors, the order of Telea's fast marching method without its
/// gradient weights, which matter little for marks of a few pixels.
///
/// Without an infrared channel, a speck cannot be told from a real detail
/// of the same size, such as a catchlight in an eye. The limits are
/// therefore tight and the key is off by default.
public enum Dust {
    /// The structuring element's half width at 300 dpi: features up to
    /// about 0.5 mm across.
    static let radiusAt300 = 3
    /// The largest speck, in pixels at 300 dpi.
    static let largestAt300 = 40
    /// The smallest, in pixels at 300 dpi (0.15 mm across): single pixels
    /// that stand out are grain of the print or noise of the sensor.
    static let smallestAt300 = 4
    /// A speck pixel stands out by this many levels, and by this many times
    /// the local texture (the standard deviation around it).
    static let minimumResidue = 48.0
    static let textureFactor = 4.0
    /// The surroundings must also be smooth: a standard deviation of at
    /// most this many levels. In textured areas (fabric, foliage, food) a
    /// highlight of the print itself looks just like a speck.
    static let smoothLimit = 6.0
    /// A speck has no other candidate within this distance, at 300 dpi
    /// (1 mm).
    static let isolationAt300 = 12
    /// The outer half width of the ring the local texture is measured on,
    /// at 300 dpi.
    static let textureRadiusAt300 = 10

    public struct Result: Sendable, Equatable {
        /// Specks painted over.
        public var specks: Int
        /// Their pixels.
        public var pixels: Int
    }

    public static func clean(_ page: RasterPage) -> (page: RasterPage, result: Result) {
        guard page.kind != .mono, page.width > 8, page.height > 8 else { return (page, Result(specks: 0, pixels: 0)) }
        let w = page.width, h = page.height
        let scale = Double(page.resolution) / 300
        let radius = max(1, Int((Double(radiusAt300) * scale).rounded()))
        let largest = Int(Double(largestAt300) * scale * scale)
        let smallest = max(1, Int((Double(smallestAt300) * scale * scale).rounded()))
        let luminance = page.kind == .rgb ? page.toGray().pixels : page.pixels
        let closed = TextContrast.closing(luminance, width: w, height: h, radius: radius)
        let opened = TextContrast.closing(luminance.map { 255 - $0 }, width: w, height: h, radius: radius).map { 255 - $0 }
        // The texture around a pixel, measured on a ring that leaves out
        // the pixel's own neighborhood, so that a speck does not raise its
        // own threshold and fine texture still counts.
        let outer = max(radius + 2, Int((Double(textureRadiusAt300) * scale).rounded()))
        let texture = ringDeviation(luminance, width: w, height: h, inner: radius + 1, outer: outer)
        var candidate = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            let dark = Double(closed[i]) - Double(luminance[i])
            let light = Double(luminance[i]) - Double(opened[i])
            let residue = max(dark, light)
            candidate[i] = residue >= minimumResidue && residue >= textureFactor * texture[i] && texture[i] <= smoothLimit
        }

        // Dust lies alone. Punctuation, the dots of an i, strokes of small
        // print, and highlights of a texture are small too, but have other
        // features nearby: a speck has no pixel that stands out from its
        // surroundings (by `minimumResidue` from the local mean) in a ring
        // from 2 px to `isolationAt300` around its bounding box.
        let meanRadius = max(2, Int((Double(isolationAt300) * scale).rounded()))
        let mean = boxMean(luminance, width: w, height: h, radius: meanRadius)
        var counts = [Int](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row = 0
            for x in 0..<w {
                row += abs(Double(luminance[y * w + x]) - mean[y * w + x]) >= minimumResidue ? 1 : 0
                counts[(y + 1) * (w + 1) + x + 1] = counts[y * (w + 1) + x + 1] + row
            }
        }
        let margin = meanRadius
        func features(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int {
            let x0 = max(0, x0), x1 = min(w, x1), y0 = max(0, y0), y1 = min(h, y1)
            return counts[y1 * (w + 1) + x1] - counts[y0 * (w + 1) + x1] - counts[y1 * (w + 1) + x0] + counts[y0 * (w + 1) + x0]
        }
        func isolated(_ component: [Int]) -> Bool {
            var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
            for i in component {
                minX = min(minX, i % w); maxX = max(maxX, i % w)
                minY = min(minY, i / w); maxY = max(maxY, i / w)
            }
            let ring = features(minX - margin, minY - margin, maxX + margin + 1, maxY + margin + 1)
                - features(minX - 2, minY - 2, maxX + 3, maxY + 3)
            // At the page's border, a speck cannot be told from the sheet's
            // edge; the edge fill handles what lies there.
            let inside = minX > margin && minY > margin && maxX < w - 1 - margin && maxY < h - 1 - margin
            return ring == 0 && inside
        }

        // Small components only; anything larger is detail.
        var mask = [Bool](repeating: false, count: w * h)
        var seen = [Bool](repeating: false, count: w * h)
        var stack: [Int] = [], component: [Int] = []
        var specks = 0
        for start in 0..<(w * h) where candidate[start] && !seen[start] {
            component.removeAll(keepingCapacity: true)
            stack.append(start)
            seen[start] = true
            var tooLarge = false
            while let i = stack.popLast() {
                component.append(i)
                if component.count > largest { tooLarge = true }
                let x = i % w, y = i / w
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let j = ny * w + nx
                        if candidate[j] && !seen[j] {
                            seen[j] = true
                            stack.append(j)
                        }
                    }
                }
            }
            guard !tooLarge, component.count >= smallest, isolated(component) else { continue }
            specks += 1
            for i in component { mask[i] = true }
        }
        guard specks > 0 else { return (page, Result(specks: 0, pixels: 0)) }
        // The speck's soft rim goes with it.
        let fill = BlankDetector.dilate(mask, w: w, h: h, radius: 1)
        let filled = inpaint(page, mask: fill)
        return (filled, Result(specks: specks, pixels: fill.reduce(0) { $0 + ($1 ? 1 : 0) }))
    }

    /// Fills the masked pixels from the rim inward: each takes the mean of
    /// its known 8-neighbors, ring by ring.
    static func inpaint(_ page: RasterPage, mask: [Bool]) -> RasterPage {
        let w = page.width, h = page.height, c = page.components
        var pixels = page.pixels
        var unknown = mask
        var ring: [Int] = (0..<(w * h)).filter { mask[$0] }
        while !ring.isEmpty {
            var next: [Int] = []
            var done: [(Int, [UInt8])] = []
            for i in ring {
                let x = i % w, y = i / w
                var sums = [Double](repeating: 0, count: c), count = 0.0
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h, !unknown[ny * w + nx] else { continue }
                        for k in 0..<c { sums[k] += Double(pixels[c * (ny * w + nx) + k]) }
                        count += 1
                    }
                }
                if count > 0 { done.append((i, sums.map { UInt8(($0 / count).rounded()) })) } else { next.append(i) }
            }
            guard !done.isEmpty else { break }
            for (i, value) in done {
                for k in 0..<c { pixels[c * i + k] = value[k] }
                unknown[i] = false
            }
            ring = next
        }
        return RasterPage(kind: page.kind, width: w, height: h, resolution: page.resolution, pixels: pixels)
    }

    /// The mean over a square window, by an integral image.
    static func boxMean(_ values: [UInt8], width w: Int, height h: Int, radius r: Int) -> [Double] {
        var sum = [Double](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row = 0.0
            for x in 0..<w {
                row += Double(values[y * w + x])
                sum[(y + 1) * (w + 1) + x + 1] = sum[y * (w + 1) + x + 1] + row
            }
        }
        var out = [Double](repeating: 0, count: w * h)
        for y in 0..<h {
            let y0 = max(0, y - r), y1 = min(h, y + r + 1)
            for x in 0..<w {
                let x0 = max(0, x - r), x1 = min(w, x + r + 1)
                out[y * w + x] = (sum[y1 * (w + 1) + x1] - sum[y0 * (w + 1) + x1] - sum[y1 * (w + 1) + x0] + sum[y0 * (w + 1) + x0])
                    / Double((y1 - y0) * (x1 - x0))
            }
        }
        return out
    }

    /// The standard deviation over a square ring: the window of half width
    /// `outer` less the one of half width `inner`, by integral images.
    static func ringDeviation(_ values: [UInt8], width w: Int, height h: Int, inner: Int, outer: Int) -> [Double] {
        var sum = [Double](repeating: 0, count: (w + 1) * (h + 1))
        var squares = sum
        for y in 0..<h {
            var row = 0.0, rowSquares = 0.0
            for x in 0..<w {
                let v = Double(values[y * w + x])
                row += v
                rowSquares += v * v
                sum[(y + 1) * (w + 1) + x + 1] = sum[y * (w + 1) + x + 1] + row
                squares[(y + 1) * (w + 1) + x + 1] = squares[y * (w + 1) + x + 1] + rowSquares
            }
        }
        func box(_ a: [Double], _ x: Int, _ y: Int, _ r: Int) -> (value: Double, count: Double) {
            let x0 = max(0, x - r), x1 = min(w, x + r + 1), y0 = max(0, y - r), y1 = min(h, y + r + 1)
            let v = a[y1 * (w + 1) + x1] - a[y0 * (w + 1) + x1] - a[y1 * (w + 1) + x0] + a[y0 * (w + 1) + x0]
            return (v, Double((x1 - x0) * (y1 - y0)))
        }
        var out = [Double](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let (s1, n1) = box(sum, x, y, outer), (s0, n0) = box(sum, x, y, inner)
                let q1 = box(squares, x, y, outer).value, q0 = box(squares, x, y, inner).value
                let n = n1 - n0
                guard n > 0 else { continue }
                let mean = (s1 - s0) / n
                out[y * w + x] = max(0, (q1 - q0) / n - mean * mean).squareRoot()
            }
        }
        return out
    }
}
