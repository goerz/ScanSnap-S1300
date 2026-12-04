// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Streak repair (processing.md §2). Dust on the glass, or a column whose
// white reference was taken with dust on it, sits on one sensor pixel for
// the whole scan and draws a vertical line. Defective columns are found in
// the backing rows of the frame (before the sheet on the front head, after
// it on the back head, whose frames start with paper) as columns that stand
// out from their neighbors by more than six times the median absolute
// deviation, and at least 4 counts. A column must show the same defect in
// the paper area, as the median over its rows, where text averages out:
// debris that arrives with the sheet marks the backing after it but not the
// sheet. Defects of one to three columns are replaced by linear
// interpolation from the good columns on either side, over the whole frame.

import ScanSnapCore

public enum Streaks {
    public struct Result: Sendable {
        /// The columns repaired.
        public let columns: [Int]
        /// Columns that stood out in the backing only.
        public let unconfirmed: Int
        /// Defects wider than `maxWidth`, left alone.
        public let wide: Int
        /// The repaired columns that read light, as dust on the white strip
        /// during the calibration leaves them.
        public var light: [Int] = []
    }

    static let madFactor = 6.0
    static let minimumDeviation = 4.0
    /// The paper's own deviation of the column, as a share of the
    /// backing's, with at least `minimumConfirmation` counts.
    static let confirmation = 0.4
    static let minimumConfirmation = 3.0
    /// The widest defect repaired, the columns on either side it is
    /// measured against, the rows kept clear of the sheet's edge, and the
    /// rows of paper left out next to it, all at 300 dpi: a speck of dust
    /// on the strip covers more columns at a higher resolution.
    static let maxWidthAt300 = 3
    static let neighborhoodAt300 = 10
    static let edgeClearanceAt300 = 15
    static let paperMarginAt300 = 200

    public static func repair(_ frame: RasterPage, outline: SheetOutline, side: Side)
        -> (page: RasterPage, result: Result) {
        let none = Result(columns: [], unconfirmed: 0, wide: 0)
        guard frame.kind != .mono else { return (frame, none) }
        let w = frame.width, h = frame.height, channels = frame.components
        let scale = Double(frame.resolution) / 300
        let maxWidth = max(2, Int((Double(maxWidthAt300) * scale).rounded()))
        let neighborhood = max(5, Int((Double(neighborhoodAt300) * scale).rounded()))
        let edgeClearance = Int((Double(edgeClearanceAt300) * scale).rounded())
        let margin = Int((Double(paperMarginAt300) * scale).rounded())
        // The backing rows, and the paper rows.
        let backing: Range<Int>, paper: Range<Int>
        let xs = stride(from: 0.0, through: Double(w - 1), by: 16).map { $0 }
        switch side {
        case .front:
            guard let top = outline.edges[.top] else { return (frame, none) }
            let first = Int(xs.map { top.value(at: $0) }.min()!.rounded(.down)) - edgeClearance
            let last = Int(xs.map { top.value(at: $0) }.max()!.rounded(.up))
            backing = 0..<max(0, first)
            paper = min(h, last + margin)..<max(min(h, last + margin), h - margin)
        case .back:
            guard let bottom = outline.edges[.bottom] else { return (frame, none) }
            let last = Int(xs.map { bottom.value(at: $0) }.max()!.rounded(.up)) + edgeClearance
            let first = Int(xs.map { bottom.value(at: $0) }.min()!.rounded(.down))
            backing = min(h, last + 1)..<h
            paper = margin..<max(margin, first - margin)
        }
        guard Double(backing.count) >= 20 * scale, paper.count >= margin else { return (frame, none) }
        let pixels = frame.pixels

        // Per column and channel, the mean over the backing rows.
        var profile = [[Double]](repeating: [Double](repeating: 0, count: w), count: channels)
        for y in backing {
            for x in 0..<w {
                for c in 0..<channels { profile[c][x] += Double(pixels[(y * w + x) * channels + c]) }
            }
        }
        let n = Double(backing.count)
        var deviation = [Double](repeating: 0, count: w)
        var mad = 0.5
        var residuals: [[Double]] = []
        for c in 0..<channels {
            let p = profile[c].map { $0 / n }
            let r = zip(p, localMedian(p, neighborhood: neighborhood)).map { $0 - $1 }
            residuals.append(r)
            mad = max(mad, 1.4826 * median(r.map(abs)))
        }
        for x in 0..<w {
            let values = residuals.map { $0[x] }
            deviation[x] = values.max { abs($0) < abs($1) }!
        }
        let limit = max(madFactor * mad, minimumDeviation)
        let flagged = (0..<w).filter { abs(deviation[$0]) > limit }
        guard !flagged.isEmpty else { return (frame, none) }

        // The same columns in the paper: the median over every second row
        // of the luminance, against its neighbors.
        func luminance(_ x: Int, _ y: Int) -> Double {
            let i = (y * w + x) * channels
            return channels == 1 ? Double(pixels[i]) : (Double(pixels[i]) + Double(pixels[i + 1]) + Double(pixels[i + 2])) / 3
        }
        var paperProfile = [Double](repeating: 0, count: w)
        let checked = Set(flagged.flatMap { x in max(0, x - neighborhood - 1)...min(w - 1, x + neighborhood + 1) })
        for x in checked {
            paperProfile[x] = median(stride(from: paper.lowerBound, to: paper.upperBound, by: 2).map { luminance(x, $0) })
        }
        var confirmed: [Int] = []
        var unconfirmed = 0
        for x in flagged {
            let around = (max(0, x - neighborhood)...min(w - 1, x + neighborhood)).filter { abs($0 - x) > 1 }
            let own = paperProfile[x] - median(around.map { paperProfile[$0] })
            if own.sign == deviation[x].sign, abs(own) >= max(minimumConfirmation, confirmation * abs(deviation[x])) {
                confirmed.append(x)
            } else {
                unconfirmed += 1
            }
        }

        // Runs of confirmed columns; a run may bridge one column that fell
        // short of the limit.
        var runs: [ClosedRange<Int>] = []
        for x in confirmed {
            if let last = runs.last, x - last.upperBound <= 2 {
                runs[runs.count - 1] = last.lowerBound...x
            } else {
                runs.append(x...x)
            }
        }
        var out = pixels
        var repaired: [Int] = []
        var light: [Int] = []
        var wide = 0
        for run in runs {
            guard run.count <= maxWidth else { wide += 1; continue }
            let left = run.lowerBound - 1, right = run.upperBound + 1
            guard left >= 0, right < w else { continue }
            for y in 0..<h {
                for x in run {
                    let t = Double(x - left) / Double(right - left)
                    for c in 0..<channels {
                        let a = Double(pixels[(y * w + left) * channels + c]), b = Double(pixels[(y * w + right) * channels + c])
                        out[(y * w + x) * channels + c] = UInt8((a + (b - a) * t).rounded())
                    }
                }
            }
            repaired += Array(run)
            if run.map({ deviation[$0] }).reduce(0, +) > 0 { light += Array(run) }
        }
        let page = RasterPage(kind: frame.kind, width: w, height: h, resolution: frame.resolution, pixels: out)
        return (repaired.isEmpty ? frame : page, Result(columns: repaired, unconfirmed: unconfirmed, wide: wide, light: light))
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// The median of the `neighborhood` columns on either side, leaving
    /// out the column and its two next neighbors, so that a defect of up
    /// to three columns does not raise its own reference.
    static func localMedian(_ values: [Double], neighborhood: Int) -> [Double] {
        values.indices.map { x in
            median((max(0, x - neighborhood)...min(values.count - 1, x + neighborhood)).filter { abs($0 - x) > 1 }.map { values[$0] })
        }
    }
}
