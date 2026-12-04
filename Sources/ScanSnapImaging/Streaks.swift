// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Streak repair (processing.md §2). Dust on the glass, or a column whose
// white reference was taken with dust on the white strip, sits on one sensor
// pixel and draws a vertical line. Defective columns are found in the
// backing rows of the frame (before the sheet on the front head, after it on
// the back head, whose frames start with paper) as columns that stand out
// from their neighbors by more than six times the median absolute
// deviation, and at least 4 counts. A defect must then show on the sheet by
// the same share of its reference columns as on the backing, on the plain
// rows of every part of the sheet along the feed: a line printed along the
// feed reads far darker than that, and debris that comes with the sheet, or
// lies on the strip where the sheet hides it, is missing from the sheet.
// Confirmed defects of one to three columns are replaced by linear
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
    /// The widest defect repaired, the columns on either side it is
    /// measured against, and the rows of backing kept clear of the sheet's
    /// edge, all at 300 dpi: a speck of dust on the strip covers more
    /// columns at a higher resolution.
    static let maxWidthAt300 = 3
    static let neighborhoodAt300 = 10
    static let edgeClearanceAt300 = 15
    /// The confirmation on the sheet: rows this far from its ends are left
    /// out (the shadow and the edge bands), the rest are read in
    /// `segments` parts along the feed, and a part counts with this many
    /// plain rows (of every second row), at 300 dpi.
    static let sheetClearanceAt300 = 40
    static let segments = 4
    static let minimumPlainRowsAt300 = 12
    /// Plain rows: the two sides of the defect within this many counts or
    /// this share of each other, and not darker than `darkReference`.
    static let flatCounts = 4.0
    static let flatShare = 0.03
    static let darkReference = 48.0
    /// The defect's departure from its reference (a share, as 0.05 for 5
    /// percent lighter) must be on the sheet what it is on the backing,
    /// within this share of it or this much, and on the backing at least
    /// `minimumRatio`. Plain rows departing from the backing's share by
    /// more than `outlierWindow`, or the share itself if larger, are print
    /// crossing the defect and left out.
    static let ratioShare = 0.5
    static let ratioTolerance = 0.015
    static let minimumRatio = 0.012
    static let outlierWindow = 0.1

    public static func repair(_ frame: RasterPage, outline: SheetOutline, side: Side)
        -> (page: RasterPage, result: Result) {
        let none = Result(columns: [], unconfirmed: 0, wide: 0)
        guard frame.kind != .mono else { return (frame, none) }
        let w = frame.width, h = frame.height, channels = frame.components
        let scale = Double(frame.resolution) / 300
        let maxWidth = max(2, Int((Double(maxWidthAt300) * scale).rounded()))
        let neighborhood = max(5, Int((Double(neighborhoodAt300) * scale).rounded()))
        let edgeClearance = Int((Double(edgeClearanceAt300) * scale).rounded())
        let clearance = Int((Double(sheetClearanceAt300) * scale).rounded())
        // The backing rows, and the sheet's rows clear of its ends.
        let backing: Range<Int>, sheet: Range<Int>
        let xs = stride(from: 0.0, through: Double(w - 1), by: 16).map { $0 }
        func extent(_ edge: EdgeLine) -> (min: Double, max: Double) {
            let values = xs.map { edge.value(at: $0) }
            return (values.min()!, values.max()!)
        }
        switch side {
        case .front:
            guard let top = outline.edges[.top].map(extent) else { return (frame, none) }
            backing = 0..<max(0, Int(top.min.rounded(.down)) - edgeClearance)
            let end = outline.edges[.bottom].map { Int(extent($0).min.rounded(.down)) } ?? h
            sheet = min(h, Int(top.max.rounded(.up)) + clearance)..<max(0, min(h, end - clearance))
        case .back:
            guard let bottom = outline.edges[.bottom].map(extent) else { return (frame, none) }
            backing = min(h, Int(bottom.max.rounded(.up)) + edgeClearance + 1)..<h
            sheet = clearance..<max(0, min(h, Int(bottom.min.rounded(.down)) - clearance))
        }
        guard Double(backing.count) >= 20 * scale, Double(sheet.count) >= 200 * scale else { return (frame, none) }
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

        // Defects: the flagged columns in runs, a run bridging one column
        // that fell short of the limit.
        var runs: [ClosedRange<Int>] = []
        for x in flagged {
            if let last = runs.last, x - last.upperBound <= 2 {
                runs[runs.count - 1] = last.lowerBound...x
            } else {
                runs.append(x...x)
            }
        }

        // Each defect must show on the sheet, read where the sheet is
        // plain: on the rows where the columns just outside the defect
        // agree, the defect reads darker or lighter than they do by the
        // share the backing showed, in every part of the sheet along the
        // feed that has enough such rows, and in at least two. A line
        // printed along the feed reads far darker than dust, and a defect
        // that came with the sheet (debris after it), or that sits on the
        // strip where the sheet hides it, is missing from the sheet's
        // plain rows. Without enough plain rows nothing is confirmed.
        let sheetRows = Array(stride(from: sheet.lowerBound, to: sheet.upperBound, by: 2))
        let parts = (0..<segments).map { k in
            Array(sheetRows[(k * sheetRows.count / segments)..<((k + 1) * sheetRows.count / segments)])
        }
        // The share is read on the half of the backing next to the sheet,
        // as the column was when the sheet passed: a speck can come off
        // the strip as the frame begins.
        let nearSheet = side == .front ? (backing.lowerBound + backing.count / 2)..<backing.upperBound
            : backing.lowerBound..<(backing.upperBound - backing.count / 2)
        let gap = max(1, Int(scale.rounded())), span = max(3, Int((3 * scale).rounded()))
        var confirmed: [ClosedRange<Int>] = []
        var unconfirmed = 0
        for run in runs {
            let left = (run.lowerBound - gap - span)..<(run.lowerBound - gap)
            let right = (run.upperBound + gap + 1)..<(run.upperBound + gap + 1 + span)
            let count = run.count { flagged.contains($0) }
            guard left.lowerBound >= 0, right.upperBound <= w,
                  let ratio = ratios(frame, run: run, left: left, right: right, rows: nearSheet, plain: false).first
            else { unconfirmed += count; continue }
            let expected = ratio - 1
            // Rows where the defect departs from the backing's share by more
            // than `outlierWindow`, or the share itself if larger, are print
            // crossing it and left out; where the defect is missing from the
            // sheet, plain paper still reads 1 and stays in.
            let window = max(outlierWindow, abs(expected))
            let measured = parts.compactMap { rows -> Double? in
                let values = ratios(frame, run: run, left: left, right: right, rows: rows, plain: true)
                    .filter { abs($0 - 1 - expected) <= window }
                guard Double(values.count) >= Double(minimumPlainRowsAt300) * scale else { return nil }
                return median(values) - 1
            }
            // Each part reads the backing's share, give or take, and at
            // least half of it, so that a sheet without the defect never
            // passes for one with it.
            let tolerance = max(ratioTolerance, ratioShare * abs(expected))
            let agrees = measured.allSatisfy { abs($0 - expected) <= tolerance && $0 * expected >= ratioShare * expected * expected }
            if abs(expected) >= minimumRatio, measured.count >= 2, agrees {
                confirmed.append(run)
            } else {
                unconfirmed += count
            }
        }

        var out = pixels
        var repaired: [Int] = []
        var light: [Int] = []
        var wide = 0
        for run in confirmed {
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

    /// The mean luminance of the columns of `run` over that of the columns
    /// `left` and `right` of it (interpolated to the run's middle), per row
    /// of `rows`. With `plain`, only the rows where the two sides agree and
    /// are not dark; without, the one ratio of the sums over all the rows,
    /// or none when the reference is dark.
    static func ratios(_ frame: RasterPage, run: ClosedRange<Int>, left: Range<Int>, right: Range<Int>, rows: some Sequence<Int>,
                       plain: Bool) -> [Double] {
        let w = frame.width, channels = frame.components, pixels = frame.pixels
        func luminance(_ x: Int, _ y: Int) -> Double {
            let i = (y * w + x) * channels
            return channels == 1 ? Double(pixels[i]) : (Double(pixels[i]) + Double(pixels[i + 1]) + Double(pixels[i + 2])) / 3
        }
        func mean(_ columns: some Collection<Int>, _ y: Int) -> Double {
            columns.reduce(0.0) { $0 + luminance($1, y) } / Double(columns.count)
        }
        let lc = Double(left.lowerBound + left.upperBound - 1) / 2, rc = Double(right.lowerBound + right.upperBound - 1) / 2
        let t = (Double(run.lowerBound + run.upperBound) / 2 - lc) / (rc - lc)
        var values: [Double] = []
        var sums = (defect: 0.0, reference: 0.0, rows: 0)
        for y in rows {
            let l = mean(left, y), r = mean(right, y)
            let reference = l + (r - l) * t, v = mean(run, y)
            if plain {
                guard min(l, r) >= darkReference, abs(l - r) <= max(flatCounts, flatShare * reference) else { continue }
                values.append(v / reference)
            } else {
                sums = (sums.defect + v, sums.reference + reference, sums.rows + 1)
            }
        }
        if plain { return values }
        return sums.rows > 0 && sums.reference / Double(sums.rows) >= darkReference ? [sums.defect / sums.reference] : []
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
