// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The front head reads the first 8 to 10 mm of each sheet up to 18 counts
// dark, in a pattern that varies across the width and from sheet to sheet,
// and nothing outside the sheet records it (Docs/processing.md, "The edge
// bands"). The back head reads the last 10 mm of each sheet 20 to 30 counts
// light, with a tail of about 10 counts out to 25 mm. Both are corrected only
// relative to the page's own background: per band of columns, the background
// near the edge is compared with the background of the same columns farther
// in, and where both are the same color their ratio is the gain. The
// correction works on the raw frame, where the band lies along the sheet's
// top (leading) or bottom (trailing) edge whatever turn the page gets later.

import Foundation
import ScanSnapCore

public enum EdgeBand {
    /// Which end of the sheet, in the order of the feed.
    public enum End: String, Sendable {
        /// The top edge of the frame: the front head's dark band.
        case leading
        /// The bottom edge of the frame: the back head's light band.
        case trailing
    }

    /// The band's extent and limits at one end, at 300 dpi.
    struct Shape {
        let depth: Double
        let reference: ClosedRange<Double>
        let gains: ClosedRange<Double>
        /// The level of a cell near the edge over the reference's.
        let ratios: ClosedRange<Double>
        let guardRows: ClosedRange<Double>
    }

    static func shape(_ end: End) -> Shape {
        switch end {
        case .leading:
            Shape(depth: depthAt300, reference: referenceAt300, gains: 1...1.2, ratios: 0.85...1.04,
                  guardRows: guardRowsAt300)
        case .trailing:
            Shape(depth: 550, reference: 600...900, gains: 0.8...1, ratios: 0.96...1.18, guardRows: 6...560)
        }
    }

    /// What the correction did.
    public struct Result: Sendable {
        public enum Method: String, Sendable {
            /// Gains from the page's own background.
            case relative
            /// No usable background at the top (a borderless picture), or no
            /// top edge: left alone.
            case none
        }

        public let method: Method
        /// The gain farthest from 1 that was applied (1 when none).
        public let maxGain: Double
        /// The share of the sheet's width that had a reference of its own.
        public let coverage: Double
        /// Per band of columns, left to right, the gain at each row from
        /// the edge (`depth` rows), or nil where nothing was applied.
        public let gains: [[Double]?]
        /// The rows from the top edge the correction covers.
        public let depth: Int
        /// Column bands where the background stepped within the top rows (a
        /// printed bar or box), whose own gains were not used.
        public var guarded: Int = 0
    }

    /// Band of columns, and for the leading end the rows covered and the
    /// reference rows, at 300 dpi.
    static let bandWidth = 32.0
    static let depthAt300 = 150.0
    static let referenceAt300 = 160.0...440.0
    /// The guard's limit for a printed edge, in counts of `edgeResidue`.
    /// A step of S counts gives 0.6 S; a steady ramp, as the band is, gives
    /// 0; the paper's noise over three column bands about 1 count.
    static let edgeLimit = 5.5
    static let guardRowsAt300 = 6.0...160.0

    /// Corrects the band at `end` of a raw frame; `outline` is the detected
    /// sheet. Returns the frame unchanged with method `.none` when there is
    /// no edge at that end or no reference anywhere.
    public static func correct(_ frame: RasterPage, outline: SheetOutline, end: End = .leading)
        -> (page: RasterPage, result: Result) {
        let scale = Double(frame.resolution) / 300
        let shape = shape(end)
        let depth = Int((shape.depth * scale).rounded())
        let none = Result(method: .none, maxGain: 1, coverage: 0, gains: [], depth: depth)
        guard frame.kind != .mono, let edge = outline.edges[end == .leading ? .top : .bottom] else { return (frame, none) }
        let w = frame.width, h = frame.height, channels = frame.components
        let inward = end == .leading ? 1 : -1
        /// The first row of paper at column `x`, and the row `k` rows in.
        func edgeRow(_ x: Int) -> Int {
            end == .leading ? Int(edge.value(at: Double(x)).rounded(.up)) : Int(edge.value(at: Double(x)).rounded(.down))
        }
        let middleRow = edge.value(at: Double(w) / 2) + Double(inward) * 400 * scale
        // Within the frame, where a slanted sheet runs past its side.
        let left = max(0, (outline.edges[.left]?.value(at: middleRow) ?? 0) + 12 * scale)
        let right = min(Double(w), (outline.edges[.right]?.value(at: middleRow) ?? Double(w)) - 12 * scale)
        let bandWidth = Self.bandWidth * scale
        let bands = Int(((right - left) / bandWidth).rounded(.down))
        guard bands >= 1 else { return (frame, none) }
        let refStart = Int(shape.reference.lowerBound * scale), refEnd = Int(shape.reference.upperBound * scale)

        let pixels = frame.pixels
        func color(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let i = (y * w + x) * channels
            if channels == 1 { let v = Double(pixels[i]); return (v, v, v) }
            return (Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
        }
        /// The background of a set of pixels: the mean color of those from 20
        /// counts below to 12 above the 90th percentile of luminance (paper
        /// noise, the sensor's column stripes, and show-through spread paper
        /// over that much; ink is darker), and their share.
        /// `below` narrows the window for the guard.
        func background(_ points: [(Int, Int)], below: Double = 20) -> (level: Double, chroma: (Double, Double, Double), share: Double)? {
            guard points.count >= 16 else { return nil }
            let colors = points.map { color($0.0, $0.1) }
            let levels = colors.map { ($0.0 + $0.1 + $0.2) / 3 }.sorted()
            let p90 = levels[Int(0.9 * Double(levels.count - 1))]
            var sum = (0.0, 0.0, 0.0), count = 0
            for c in colors where (-below...12).contains((c.0 + c.1 + c.2) / 3 - p90) {
                sum = (sum.0 + c.0, sum.1 + c.1, sum.2 + c.2)
                count += 1
            }
            guard count > 0 else { return nil }
            let level = (sum.0 + sum.1 + sum.2) / Double(3 * count)
            guard level > 20 else { return nil }
            return (level, (sum.0 / Double(count) / level, sum.1 / Double(count) / level, sum.2 / Double(count) / level),
                    Double(count) / Double(points.count))
        }

        // The background of every single row of each band, for the guard.
        let guardRows = Int(shape.guardRows.lowerBound * scale)..<Int(shape.guardRows.upperBound * scale)
        let span = Int((6 * scale).rounded())
        let rowLevels: [[Double?]] = (0..<bands).map { b in
            let x0 = Int(left + Double(b) * bandWidth), x1 = min(w, Int(left + Double(b + 1) * bandWidth))
            return (0..<(guardRows.upperBound + span + 1)).map { k in
                var points: [(Int, Int)] = []
                for x in x0..<x1 {
                    let y = edgeRow(x) + inward * k
                    if y >= 0 && y < h { points.append((x, y)) }
                }
                // Only rows that are nearly all background: next to the
                // letters of a line of text, paper reads a few counts dark.
                guard let row = background(points, below: 8), row.share >= 0.8 else { return nil }
                return row.level
            }
        }
        /// The lowest row of band `b` where the background, averaged over
        /// the band and its neighbors, steps like a printed edge.
        func lowestEdge(_ b: Int) -> Int? {
            let group = [b - 1, b, b + 1].filter { $0 >= 0 && $0 < bands }
            func level(_ k: Int) -> Double? {
                // The band itself, with whichever neighbors have a value (at
                // the sideways end of a bar the mixed rows have none).
                guard rowLevels[b][k] != nil else { return nil }
                let values = group.compactMap { rowLevels[$0][k] }
                return values.reduce(0, +) / Double(values.count)
            }
            func mean(_ rows: ClosedRange<Int>) -> Double? {
                let values = rows.compactMap(level)
                return values.count == rows.count ? values.reduce(0, +) / Double(values.count) : nil
            }
            let near = max(1, span / 2)
            var lowest: Int?
            for k in guardRows {
                // The change across the middle rows, less the share of it a
                // steady ramp would give (4 of 10 rows between centers).
                guard let a = mean((k - near)...(k - 1)), let c = mean((k + 1)...(k + near)),
                      let a2 = mean((k - span)...(k - span + near - 1)), let c2 = mean((k + span - near + 1)...(k + span))
                else { continue }
                let residue = (c - a) - Double(near + 1) / Double(2 * span - near + 1) * (c2 - a2)
                if abs(residue) > edgeLimit { lowest = k }
            }
            return lowest
        }

        var gains: [[Double]?] = Array(repeating: nil, count: bands)
        var guarded = 0
        for b in 0..<bands {
            let x0 = Int(left + Double(b) * bandWidth), x1 = min(w, Int(left + Double(b + 1) * bandWidth))
            func row(_ k: Int, span: Int) -> [(Int, Int)] {
                var points: [(Int, Int)] = []
                for x in x0..<x1 {
                    let first = edgeRow(x)
                    for dy in 0..<span {
                        let y = first + inward * (k + dy)
                        if y >= 0 && y < h { points.append((x, y)) }
                    }
                }
                return points
            }
            var reference: [(Int, Int)] = []
            for k in stride(from: refStart, to: refEnd, by: 4) { reference += row(k, span: 1) }
            guard let ref = background(reference), ref.share >= 0.5 else { continue }
            // The rows near the edge, in cells of three rows. A cell fails on its own (a
            // line of print in it), and failed cells are filled along the
            // rows from their neighbors, as long as no gap is longer than a
            // line of large type and the sharp part at the edge is seen.
            var levels: [Double?] = (0..<depth).map { k in
                guard let cell = background(row(max(0, k - 1), span: 3)), cell.share >= 0.4,
                      abs(cell.chroma.0 - ref.chroma.0) < 0.04, abs(cell.chroma.1 - ref.chroma.1) < 0.04,
                      abs(cell.chroma.2 - ref.chroma.2) < 0.04,
                      shape.ratios.contains(cell.level / ref.level)
                else { return nil }
                return cell.level
            }
            // The guard: a light printed bar or box at the edge is
            // background too, and would be brought to the paper beyond it.
            // The band is smooth along the feed; a printed bar ends in a
            // step. Rows nearer the edge than the farthest step get no gain
            // of their own.
            if let lowestStep = lowestEdge(b) {
                guarded += 1
                for k in 0..<min(depth, lowestStep + 1) { levels[k] = nil }
            }
            let valid = levels.indices.filter { levels[$0] != nil }
            let maxGap = Int(40 * scale)
            guard Double(valid.count) >= 0.5 * Double(depth), let first = valid.first, first <= Int(6 * scale),
                  zip(valid, valid.dropFirst()).allSatisfy({ $1 - $0 <= maxGap }),
                  depth - 1 - valid.last! <= maxGap
            else { continue }
            for k in 0..<depth where levels[k] == nil {
                let l = valid.last { $0 < k }, r = valid.first { $0 > k }
                switch (l, r) {
                case let (l?, r?): levels[k] = levels[l]! + (levels[r]! - levels[l]!) * Double(k - l) / Double(r - l)
                case let (l?, nil): levels[k] = levels[l]
                case let (nil, r?): levels[k] = levels[r]
                default: break
                }
            }
            // Smoothed over five rows, within the end's limits (never
            // darkening the leading end, never lightening the trailing
            // one), and going to exactly 1 over the last quarter of the band.
            var g = levels.map { min(shape.gains.upperBound, max(shape.gains.lowerBound, ref.level / $0!)) }
            g = g.indices.map { k in
                let lo = max(0, k - 2), hi = min(g.count - 1, k + 2)
                return g[lo...hi].reduce(0, +) / Double(hi - lo + 1)
            }
            let taperStart = 0.75 * Double(depth)
            for k in g.indices where Double(k) > taperStart {
                let t = (Double(k) - taperStart) / (Double(depth) - taperStart)
                g[k] = 1 + (g[k] - 1) * 0.5 * (1 + cos(.pi * min(1, t)))
            }
            gains[b] = g
        }
        let covered = gains.filter { $0 != nil }.count
        guard covered > 0 else {
            return (frame, Result(method: .none, maxGain: 1, coverage: 0, gains: gains, depth: depth, guarded: guarded))
        }

        // Bands without a reference take their neighbors' gains only when
        // there are neighbors on both sides.
        var filled = gains
        for b in 0..<bands where gains[b] == nil {
            guard let l = (0..<b).last(where: { gains[$0] != nil }), let r = (b + 1..<bands).first(where: { gains[$0] != nil })
            else { continue }
            let t = Double(b - l) / Double(r - l)
            filled[b] = zip(gains[l]!, gains[r]!).map { $0 + ($1 - $0) * t }
        }
        // Across bands: a three-band average, so that band borders don't
        // show.
        let smooth: [[Double]?] = filled.indices.map { b in
            guard filled[b] != nil else { return nil }
            let near = [b - 1, b, b + 1].filter { $0 >= 0 && $0 < bands }.compactMap { filled[$0] }
            return (0..<depth).map { k in near.reduce(0) { $0 + $1[k] } / Double(near.count) }
        }

        var out = pixels
        let firstBand = smooth.firstIndex { $0 != nil }!, lastBand = smooth.lastIndex { $0 != nil }!
        let sheetLeft = Int(max(0, left - 12 * scale)), sheetRight = Int(min(Double(w), right + 12 * scale))
        for x in sheetLeft..<sheetRight {
            // The band position of this column, between band centers.
            let position = (Double(x) - left) / bandWidth - 0.5
            var b0 = Int(position.rounded(.down)), b1 = b0 + 1
            var t = position - Double(b0)
            b0 = min(max(b0, firstBand), lastBand)
            b1 = min(max(b1, firstBand), lastBand)
            if b0 == b1 { t = 0 }
            guard let g0 = smooth[b0] ?? smooth[b1], let g1 = smooth[b1] ?? smooth[b0] else { continue }
            let edgeAt = edge.value(at: Double(x))
            let rows = end == .leading
                ? max(0, Int(edgeAt.rounded(.down)))..<min(h, Int(edgeAt) + depth)
                : max(0, Int(edgeAt) - depth + 1)..<min(h, Int(edgeAt.rounded(.up)) + 1)
            for y in rows {
                let k = Double(inward) * (Double(y) - edgeAt)
                guard k >= 0 else { continue }
                let k0 = min(depth - 1, Int(k)), k1 = min(depth - 1, k0 + 1), u = k - Double(k0)
                let a = g0[k0] + (g0[k1] - g0[k0]) * u, c = g1[k0] + (g1[k1] - g1[k0]) * u
                let gain = a + (c - a) * t
                guard abs(gain - 1) > 0.0001 else { continue }
                let i = (y * w + x) * channels
                for ch in 0..<channels { out[i + ch] = UInt8(min(255, (Double(out[i + ch]) * gain).rounded())) }
            }
        }
        let maxGain = smooth.compactMap { $0 }.joined().max { abs($0 - 1) < abs($1 - 1) } ?? 1
        let page = RasterPage(kind: frame.kind, width: w, height: h, resolution: frame.resolution, pixels: out)
        return (page, Result(method: .relative, maxGain: maxGain, coverage: Double(covered) / Double(bands),
                             gains: smooth, depth: depth, guarded: guarded))
    }
}
