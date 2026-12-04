// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The dewarp (processing.md §5). A sheet-fed scan is distorted along one
// axis only: each scan line is a straight, undistorted line across the
// sheet, and what changes from line to line is where the sheet was, its
// lateral position and its angle. The deskew takes out the constant part;
// the dewarp takes out the rest, as a correction per frame row that the
// resampler applies after the affine map, in the same single pass.
//
// The side edges, traced from corner to corner, are smoothed by a penalized
// cubic B-spline (Eilers and Marx, "Flexible smoothing with B-splines and
// penalties", Statistical Science 11, 1996), fitted by iteratively
// reweighted least squares with Tukey's biweight, so that a torn corner or
// a punched hole does not pull it. The part of their departure from the
// straight lines the deskew uses that both edges share is the lateral shift
// of each row. A change of the edges' slope may also be a turn of the sheet,
// which tilts the content of the row; on the recorded sheets the text
// followed it too loosely to use (`turnFromSides`). Where no side edge
// shows, the angles of the top and bottom edges give the sheet's turn
// between the start and the end of the feed, taken as linear along it.

import Foundation
import ScanSnapCore

public enum Dewarp {
    /// Knots of the smoothing spline are this far apart along the feed.
    static let knotSpacingMM = 25.0
    /// The weight of the spline's roughness penalty, per point in a knot
    /// interval.
    static let smoothing = 0.5
    /// Limits at 300 dpi. A side edge needs this many points that agree with
    /// its curve, and this share of all its points.
    static let minimumPoints = 40
    static let minimumShare = 0.7
    /// The scatter of the points about the curve (a standard deviation
    /// from the median absolute deviation) may be at most this.
    static let maximumScatter = 1.2
    /// The two side edges' bends may differ by at most this, in pixels;
    /// more means one of them was not traced well. (They do differ: many
    /// sheets read up to 3 px narrower near their ends.)
    static let maximumDisagreement = 4.0
    /// The bend a feed can plausibly give, about twice what this scanner
    /// was seen to do (side edges within ±2.5 px, a sideways drift of 5 px
    /// at the start of the feed), and the turn, in degrees.
    static let maximumShift = 8.0
    static let maximumTurn = 1.5
    /// The largest difference between the angles of the top and bottom
    /// edges that is taken as a turn during the feed, in degrees. The side
    /// edges of the recorded sheets turned by at most 0.2° from start to
    /// end; their top and bottom edges differ by up to 0.3° on most
    /// sheets, and by 0.8° on one, more than its side edges turned.
    static let maximumEndTurn = 0.3
    /// A correction that moves no pixel by more than this is not applied.
    static let negligible = 0.3
    /// How much of the change in the side edges' slope is taken as a turn
    /// of the sheet, which tilts the rows' content, rather than a sideways
    /// slide, which only shifts it. Both bend the edges alike. On the
    /// recorded sheets the text lines, in strips along the feed, followed
    /// the turn the edges predict only in part and loosely (a regression
    /// slope of 0.28 ± 0.06, correlation 0.25), and tilting the rows
    /// changed how level the strips are by less than 0.005°. So the side
    /// edges shift the rows only, which cannot tilt a line of text.
    static let turnFromSides = 0.0

    /// What the dewarp found and did, for the -v details.
    public struct Result: Sendable {
        public enum Outcome: String, Sendable {
            /// The rows were corrected.
            case corrected
            /// The edges are straight already.
            case straight
            /// The edges were not traced well enough: the page is deskewed
            /// only.
            case refused
        }

        public let outcome: Outcome
        /// What the correction is based on: "side edges" or "top and bottom
        /// edges"; empty without either.
        public let source: String
        /// The largest lateral shift of a row, in frame pixels, and the
        /// largest change of the sheet's angle along the feed, in degrees.
        public let shift: Double
        public let turn: Double
        /// One line for the -v details.
        public let detail: String
    }

    /// The correction of each frame row, applied to the affine map's source
    /// position `p`: the row's content is tilted by `tilt` about the
    /// sheet's middle line (the sheet's angle there, less the deskew's), and
    /// shifted sideways by `shift`.
    public struct RowMap: Sendable {
        /// Per frame row `i` (the row's center at `i + 0.5`, as in the
        /// edge points); `tilt` is empty when no row is tilted.
        let shift: [Double]
        let tilt: [Double]
        /// The column of the sheet's middle at frame row y:
        /// `middle + middleSlope * y`.
        let middle: Double
        let middleSlope: Double

        @inline(__always)
        static func value(_ table: [Double], _ y: Double) -> Double {
            let t = y - 0.5
            if t <= 0 { return table[0] }
            let i = Int(t)
            if i >= table.count - 1 { return table[table.count - 1] }
            let f = t - Double(i)
            return table[i] + f * (table[i + 1] - table[i])
        }

        /// The frame position that the affine map's `p` comes from on the
        /// sheet as it was fed. The row is found by two fixed-point steps
        /// (the tilt changes little over the few rows it moves).
        @inline(__always)
        public func apply(_ p: SIMD2<Double>) -> SIMD2<Double> {
            var y = p.y
            if !tilt.isEmpty {
                let u = p.x - (middle + middleSlope * p.y)
                y = p.y + Self.value(tilt, p.y + Self.value(tilt, p.y) * u) * u
            }
            return SIMD2(p.x + Self.value(shift, y), y)
        }
    }

    /// Plans the correction of one side. `outline` is the side's outline
    /// (with its traces), `ends` the top and bottom edges of a sheet as wide
    /// as the frame (when `outline` has no edges of its own), `feedScale` the
    /// scanned over the true length along the feed. `turnShare` replaces
    /// `turnFromSides`, for the tests.
    static func plan(outline: SheetOutline?, ends: SheetOutline?, frameWidth: Int, frameHeight: Int,
                     resolution: Int, feedScale: Double, turnShare: Double = turnFromSides) -> (rows: RowMap?, result: Result) {
        let scale = Double(resolution) / 300
        let own = outline.map { o in SheetOutline.Edge.allCases.filter { o.edges[$0] != nil && !o.borrowed.contains($0) } } ?? []
        let sides = own.filter { $0 == .left || $0 == .right }
        if let outline, sides.count == 2 {
            return fromSides(outline, frameHeight: frameHeight, scale: scale, feedScale: feedScale, turnShare: turnShare)
        }
        if sides.count == 1 {
            return (nil, Result(outcome: .refused, source: "\(sides[0].rawValue) edge", shift: 0, turn: 0,
                                detail: "dewarp: only the \(sides[0].rawValue) edge was found, and the bend of one edge "
                                    + "cannot be told from a worn edge, so the page is only deskewed"))
        }
        let source = outline.flatMap { o in own.contains(.top) && own.contains(.bottom) ? o : nil } ?? ends
        if let source, let top = source.edges[.top], let bottom = source.edges[.bottom] {
            return fromEnds(top: top, bottom: bottom, frameWidth: frameWidth, frameHeight: frameHeight, scale: scale,
                            feedScale: feedScale)
        }
        return (nil, Result(outcome: .refused, source: "", shift: 0, turn: 0,
                            detail: "dewarp: no side edges, and no top and bottom edges of this side, so the page is only deskewed"))
    }

    /// From the traced side edges: each row is shifted by the part of the
    /// bend that both edges share (the smaller of the two departures from
    /// their straight lines where they bend the same way, none where they
    /// bend apart), so that a worn edge, or a sheet that reads narrower
    /// near its ends, moves nothing.
    static func fromSides(_ outline: SheetOutline, frameHeight: Int, scale: Double, feedScale k: Double,
                          turnShare: Double) -> (rows: RowMap?, result: Result) {
        let source = "side edges"
        func refuse(_ why: String) -> (RowMap?, Result) {
            (nil, Result(outcome: .refused, source: source, shift: 0, turn: 0, detail: "dewarp: \(why), so the page is only deskewed"))
        }
        let spacing = knotSpacingMM / 25.4 * 300 * scale
        // Each edge's departure from its straight line, per frame row.
        var departures: [[Double]] = []
        var traced: [ClosedRange<Double>] = []
        for edge in [SheetOutline.Edge.left, .right] {
            let line = outline.edges[edge]!
            let points = outline.traces[edge] ?? []
            guard points.count >= minimumPoints,
                  let fit = EdgeCurve.fit(points, near: line, spacing: spacing, scale: scale) else {
                return refuse("too few points along the \(edge.rawValue) edge (\(points.count))")
            }
            if fit.inliers < minimumPoints || Double(fit.inliers) < minimumShare * Double(points.count) {
                return refuse("only \(fit.inliers) of \(points.count) points along the \(edge.rawValue) edge follow a smooth curve")
            }
            // Below 300 dpi the points' rounding to whole pixels sets the
            // scatter, not the edge.
            if fit.scatter > maximumScatter * max(1, scale) {
                return refuse(String(format: "the %@ edge's points scatter by %.1f px about its curve", edge.rawValue, fit.scatter))
            }
            if fit.gap > max(spacing, 0.2 * fit.span) {
                return refuse(String(format: "the %@ edge was not found over %.0f mm of its length", edge.rawValue,
                                     fit.gap / scale / 300 * 25.4))
            }
            // Edge points are in row indices; the tables are too.
            departures.append((0..<frameHeight).map { i in fit.value(at: Double(i)) - line.value(at: Double(i)) })
            traced.append(fit.t0...(fit.t0 + fit.span))
        }
        // Compared where both edges were traced.
        let lo = max(0, Int(max(traced[0].lowerBound, traced[1].lowerBound)))
        let hi = min(frameHeight, Int(min(traced[0].upperBound, traced[1].upperBound)))
        let disagreement = lo < hi ? (lo..<hi).map { abs(departures[0][$0] - departures[1][$0]) }.max() ?? 0 : 0
        if disagreement > maximumDisagreement * scale {
            return refuse(String(format: "the two side edges bend differently, by up to %.1f px", disagreement))
        }
        let shift = zip(departures[0], departures[1]).map { a, b in a * b <= 0 ? 0 : (abs(a) < abs(b) ? a : b) }
        // A turn changes both edges' slope alike: from their mean.
        var tilt: [Double] = []
        if turnShare != 0 {
            let mean = zip(departures[0], departures[1]).map { ($0 + $1) / 2 }
            tilt = (0..<frameHeight).map { i in
                let a = max(0, i - 1), b = min(frameHeight - 1, i + 1)
                return -turnShare * k * k * (mean[b] - mean[a]) / Double(max(1, b - a))
            }
        }
        let lines = [outline.edges[.left]!, outline.edges[.right]!]
        let middleRow = Double(frameHeight) / 2
        return finish(shift: shift, tilt: tilt, feedScale: k, middle: (lines[0].offset + lines[1].offset) / 2,
                      middleSlope: (lines[0].slope + lines[1].slope) / 2,
                      halfWidth: abs(lines[1].value(at: middleRow) - lines[0].value(at: middleRow)) / 2,
                      scale: scale, source: source, refuse: refuse)
    }

    /// From the angles of the top and bottom edges: the sheet's angle runs
    /// linearly from the one to the other along the feed, about their mean,
    /// which is what the deskew takes out. Only the turn is corrected; how
    /// the sheet moved sideways is not known without its side edges.
    static func fromEnds(top: EdgeLine, bottom: EdgeLine, frameWidth: Int, frameHeight: Int, scale: Double,
                         feedScale k: Double) -> (rows: RowMap?, result: Result) {
        let source = "top and bottom edges"
        func refuse(_ why: String) -> (RowMap?, Result) {
            (nil, Result(outcome: .refused, source: source, shift: 0, turn: 0, detail: "dewarp: \(why), so the page is only deskewed"))
        }
        for (name, line) in [("top", top), ("bottom", bottom)] where Double(line.inliers) < minimumShare * Double(line.candidates) {
            return refuse("the \(name) edge is not straight enough to give an angle")
        }
        let center = Double(frameWidth) / 2
        let yTop = top.value(at: center), yBottom = bottom.value(at: center)
        guard yBottom - yTop > 100 * scale else { return refuse("the sheet is too short") }
        let apart = abs(atan(bottom.slope) - atan(top.slope)) * 180 / .pi
        if apart > maximumEndTurn {
            return refuse(String(format: "the top and bottom edges are %.2f° apart, more than a feed plausibly turns a sheet", apart))
        }
        // The angle less its mean, as a slope, at row y; a row of content
        // spans k times as many rows as the sheet's own slope gives.
        let middleRow = (yTop + yBottom) / 2
        let rate = (bottom.slope - top.slope) / (yBottom - yTop)
        let tilt = (0..<frameHeight).map { i in k * rate * (Double(i) - middleRow) }
        return finish(shift: [Double](repeating: 0, count: frameHeight), tilt: tilt, feedScale: k, middle: center,
                      middleSlope: 0, halfWidth: Double(frameWidth) / 2, scale: scale,
                      source: String(format: "%@, %.2f° apart", source, apart), refuse: refuse)
    }

    /// The row map, unless it is implausible or moves nothing.
    static func finish(shift: [Double], tilt: [Double], feedScale k: Double, middle: Double, middleSlope: Double,
                       halfWidth: Double, scale: Double, source: String,
                       refuse: (String) -> (RowMap?, Result)) -> (rows: RowMap?, result: Result) {
        guard shift.count >= 2 else { return refuse("the frame is too short") }
        let largestShift = shift.map(abs).max() ?? 0
        let largestTilt = tilt.map(abs).max() ?? 0
        let turn = atan(largestTilt / k) * 180 / .pi
        if largestShift > maximumShift * scale {
            return refuse(String(format: "the %@ bend by %.1f px, more than a feed plausibly gives", source, largestShift))
        }
        if turn > maximumTurn {
            return refuse(String(format: "the %@ turn by %.2f°, more than a feed plausibly gives", source, turn))
        }
        let moved = max(largestShift, largestTilt * halfWidth)
        if moved < negligible * scale {
            return (nil, Result(outcome: .straight, source: source, shift: largestShift, turn: turn,
                                detail: String(format: "dewarp: by the %@, no row moves by more than %.2f px, so nothing is corrected",
                                               source, moved)))
        }
        var parts: [String] = []
        if largestShift >= negligible * scale { parts.append(String(format: "shifted by up to %.1f px", largestShift)) }
        if largestTilt * halfWidth >= negligible * scale { parts.append(String(format: "turned by up to %.2f°", turn)) }
        let detail = "dewarp: by the \(source), rows " + parts.joined(separator: " and ")
        let anyTilt = tilt.contains { $0 != 0 }
        return (RowMap(shift: shift, tilt: anyTilt ? tilt : [], middle: middle, middleSlope: middleSlope),
                Result(outcome: .corrected, source: source, shift: largestShift, turn: turn, detail: detail))
    }
}

/// A smooth curve through a side edge's points, `column = f(row)`: a cubic
/// B-spline on uniform knots with a penalty on the second differences of
/// its coefficients (a P-spline), refitted with outliers weighted down.
/// Beyond the points it continues along its end slope.
struct EdgeCurve {
    let t0: Double
    let h: Double
    let intervals: Int
    let coefficients: [Double]
    /// The standard deviation of the points about the curve, from their
    /// median absolute deviation.
    let scatter: Double
    /// Points within 2.5 scatters of the curve, and all points.
    let inliers: Int
    let points: Int
    /// The rows covered, and the longest stretch without an agreeing point.
    let span: Double
    let gap: Double

    /// The curve within the knots.
    func inside(_ t: Double) -> Double {
        let x = (t - t0) / h
        let i = min(max(Int(x.rounded(.down)), 0), intervals - 1)
        let s = x - Double(i)
        let basis = Self.basis(s)
        return (0..<4).reduce(0.0) { $0 + coefficients[i + $1] * basis[$1] }
    }

    func value(at t: Double) -> Double {
        let end = t0 + Double(intervals) * h
        if t < t0 { return inside(t0) + (t - t0) * (inside(t0 + 1) - inside(t0)) }
        if t > end { return inside(end) + (t - end) * (inside(end) - inside(end - 1)) }
        return inside(t)
    }

    /// The uniform cubic B-spline's four weights at fraction `s` of an
    /// interval.
    static func basis(_ s: Double) -> [Double] {
        let s2 = s * s, s3 = s2 * s, m = 1 - s
        return [m * m * m / 6, (3 * s3 - 6 * s2 + 4) / 6, (-3 * s3 + 3 * s2 + 3 * s + 1) / 6, s3 / 6]
    }

    /// Fits `points` (row, column), starting from those near `line`.
    static func fit(_ points: [SIMD2<Double>], near line: EdgeLine, spacing: Double, scale: Double) -> EdgeCurve? {
        let sorted = points.sorted { $0.x < $1.x }
        guard let first = sorted.first?.x, let last = sorted.last?.x, last > first else { return nil }
        let span = last - first
        let intervals = max(2, min(16, Int((span / spacing).rounded())))
        let h = span / Double(intervals)
        let m = intervals + 3
        let floor = 0.4 * max(1, scale)
        var weights = sorted.map { abs($0.y - line.value(at: $0.x)) <= 6 * max(1, scale) ? 1.0 : 0 }
        let lambda = Dewarp.smoothing * Double(sorted.count) / Double(intervals)
        var coefficients = [Double](repeating: 0, count: m)
        var residuals = [Double](repeating: 0, count: sorted.count)
        var scatter = floor
        let rows = sorted.map { p -> (Int, [Double]) in
            let x = (p.x - first) / h
            let i = min(max(Int(x.rounded(.down)), 0), intervals - 1)
            return (i, basis(x - Double(i)))
        }
        for _ in 0..<12 {
            var a = [Double](repeating: 0, count: m * m)
            var b = [Double](repeating: 0, count: m)
            for (k, (i, w)) in rows.enumerated() where weights[k] > 0 {
                for r in 0..<4 {
                    b[i + r] += weights[k] * w[r] * sorted[k].y
                    for c in 0..<4 { a[(i + r) * m + i + c] += weights[k] * w[r] * w[c] }
                }
            }
            // The penalty: lambda times the squared second differences.
            for j in 0..<(m - 2) {
                let d = [1.0, -2, 1]
                for r in 0..<3 {
                    for c in 0..<3 { a[(j + r) * m + j + c] += lambda * d[r] * d[c] }
                }
            }
            guard let solution = solve(a, b, m) else { return nil }
            coefficients = solution
            for (k, (i, w)) in rows.enumerated() {
                residuals[k] = sorted[k].y - (0..<4).reduce(0.0) { $0 + coefficients[i + $1] * w[$1] }
            }
            let magnitudes = residuals.map(abs).sorted()
            scatter = max(floor, 1.4826 * magnitudes[magnitudes.count / 2])
            let c = 4.685 * scatter
            weights = residuals.map { r in abs(r) < c ? pow(1 - (r / c) * (r / c), 2) : 0 }
        }
        let agreeing = zip(sorted, residuals).filter { abs($0.1) <= max(2.5 * scatter, 1.5 * max(1, scale)) }.map(\.0.x)
        var gap = agreeing.isEmpty ? span : max(agreeing.first! - first, last - agreeing.last!)
        for (p, q) in zip(agreeing, agreeing.dropFirst()) { gap = max(gap, q - p) }
        return EdgeCurve(t0: first, h: h, intervals: intervals, coefficients: coefficients, scatter: scatter,
                         inliers: agreeing.count, points: sorted.count, span: span, gap: gap)
    }

    /// Solves the symmetric positive definite system `a x = b` (row-major
    /// `m` x `m`) by Cholesky decomposition, or nil when it is singular.
    static func solve(_ a: [Double], _ b: [Double], _ m: Int) -> [Double]? {
        var l = [Double](repeating: 0, count: m * m)
        for i in 0..<m {
            for j in 0...i {
                var sum = a[i * m + j]
                for k in 0..<j { sum -= l[i * m + k] * l[j * m + k] }
                if i == j {
                    guard sum > 1e-12 else { return nil }
                    l[i * m + i] = sum.squareRoot()
                } else {
                    l[i * m + j] = sum / l[j * m + j]
                }
            }
        }
        var y = [Double](repeating: 0, count: m)
        for i in 0..<m {
            var sum = b[i]
            for k in 0..<i { sum -= l[i * m + k] * y[k] }
            y[i] = sum / l[i * m + i]
        }
        var x = [Double](repeating: 0, count: m)
        for i in stride(from: m - 1, through: 0, by: -1) {
            var sum = y[i]
            for k in (i + 1)..<m { sum -= l[k * m + i] * x[k] }
            x[i] = sum / l[i * m + i]
        }
        return x
    }
}
