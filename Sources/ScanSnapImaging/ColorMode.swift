// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Color mode detection (Docs/processing.md, "Color, gray, or black and
// white"): color when the page has colored content away from its edges, gray
// when it has flat shades between ink and paper (pictures, shaded areas),
// black and white otherwise. Measured on a copy reduced 4 x 4 by averaging,
// with 16 mm at the edges left out (edge shadows; ScanSnap Manager ignores
// color there too). The averaging also cancels the color fringes the three
// LEDs leave on black print, which are of opposite color on the top and
// bottom of a stroke: on black-text pages they reach a chroma of 72 at half
// resolution and 41 at a quarter. Along a long edge (the top of a bold
// heading) they don't cancel, so colored pixels on an edge along the feed are
// not counted.

import ScanSnapCore

public enum ColorMode {
    public struct Decision: Sendable {
        public let mode: Settings.Mode
        public let reason: String
        /// The share of colored pixels, and of flat midtones.
        public let color: Double
        public let gray: Double
    }

    static let reduction = 4
    static let marginMM = 16.0
    /// A pixel of the reduced copy is colored above this chroma (the
    /// largest channel less the smallest).
    static let chromaLimit = 45.0
    /// ... unless the blocks above and below differ by this share of the
    /// paper level: an edge along the feed, where the fringes are.
    static let fringeEdge = 0.2
    /// The page is color with this share of colored pixels (about 9 mm²
    /// on a letter page).
    static let colorShare = 0.0002
    /// Midtones lie between these shares of the paper level, and are flat
    /// when their 5 x 5 neighborhood spans less than `flatRange` counts;
    /// text and show-through are not flat at this scale.
    static let midtones = 0.15...0.88
    static let flatRange = 16.0
    /// The page is gray with this share of flat midtones (about 4 cm²).
    static let grayShare = 0.01
    /// Automatic mode keeps a page in gray when black and white would lose
    /// faint marks of its own over this share of it (`LostMarks`).
    public static let lostLimit = 0.0001

    /// Decides the mode of `page` (after the background step, whose result
    /// is `background`).
    public static func decide(_ page: RasterPage, background: Background.Result?) -> Decision {
        if let background, background.decision == .keep, background.tinted {
            return Decision(mode: .color, reason: "tinted paper", color: 0, gray: 0)
        }
        let f = reduction
        let margin = Int(marginMM / 25.4 * Double(page.resolution))
        let x0 = margin, y0 = margin
        let w = (page.width - 2 * margin) / f, h = (page.height - 2 * margin) / f
        guard w > 8, h > 8 else { return Decision(mode: page.kind == .rgb ? .color : .gray, reason: "too small to tell", color: 0, gray: 0) }
        let channels = page.components
        guard channels > 0, page.kind != .mono else { return Decision(mode: .mono, reason: "black and white", color: 0, gray: 0) }
        var lum = [Double](repeating: 0, count: w * h)
        var chroma = [Double](repeating: 0, count: w * h)
        let pixels = page.pixels
        for y in 0..<h {
            for x in 0..<w {
                var sum = (0, 0, 0)
                for dy in 0..<f {
                    let row = (y0 + y * f + dy) * page.width
                    for dx in 0..<f {
                        let i = (row + x0 + x * f + dx) * channels
                        if channels == 1 {
                            sum.0 += Int(pixels[i])
                        } else {
                            sum = (sum.0 + Int(pixels[i]), sum.1 + Int(pixels[i + 1]), sum.2 + Int(pixels[i + 2]))
                        }
                    }
                }
                let n = Double(f * f)
                if channels == 1 {
                    lum[y * w + x] = Double(sum.0) / n
                } else {
                    let c = (Double(sum.0) / n, Double(sum.1) / n, Double(sum.2) / n)
                    lum[y * w + x] = (c.0 + c.1 + c.2) / 3
                    chroma[y * w + x] = max(c.0, c.1, c.2) - min(c.0, c.1, c.2)
                }
            }
        }
        // The paper level: the 90th percentile.
        let paper = lum.sorted()[Int(0.9 * Double(lum.count - 1))]
        // Fringes sit on edges along the feed, where the blocks above and
        // below differ; color inside an area or a thin colored stroke with
        // paper on both sides has none.
        var colored = 0
        for y in 1..<(h - 1) {
            for x in 0..<w where chroma[y * w + x] > chromaLimit {
                if abs(lum[(y - 1) * w + x] - lum[(y + 1) * w + x]) < fringeEdge * paper { colored += 1 }
            }
        }
        let color = Double(colored) / Double(w * h)
        if color >= colorShare {
            return Decision(mode: .color, reason: String(format: "colored content (%.2f%% of the page)", color * 100),
                            color: color, gray: 0)
        }
        let low = midtones.lowerBound * paper, high = midtones.upperBound * paper
        // Flat: the 5 x 5 range, from running row minima and maxima.
        var rowMin = [Double](repeating: 0, count: w * h), rowMax = [Double](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var lo = Double.infinity, hi = -Double.infinity
                for dx in max(0, x - 2)...min(w - 1, x + 2) {
                    let v = lum[y * w + dx]
                    lo = min(lo, v); hi = max(hi, v)
                }
                rowMin[y * w + x] = lo; rowMax[y * w + x] = hi
            }
        }
        var flat = 0
        for y in 2..<(h - 2) {
            for x in 2..<(w - 2) {
                let v = lum[y * w + x]
                guard v >= low && v <= high else { continue }
                var lo = Double.infinity, hi = -Double.infinity
                for dy in -2...2 {
                    lo = min(lo, rowMin[(y + dy) * w + x]); hi = max(hi, rowMax[(y + dy) * w + x])
                }
                if hi - lo < flatRange { flat += 1 }
            }
        }
        let gray = Double(flat) / Double(w * h)
        if gray >= grayShare {
            return Decision(mode: .gray, reason: String(format: "shades or pictures (%.1f%% of the page)", gray * 100),
                            color: color, gray: gray)
        }
        return Decision(mode: .mono, reason: "text and lines only", color: color, gray: gray)
    }
}
