// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The dewarp (Docs/processing.md, "Straightening, cropping, and the size"). A
// sheet-fed scan is distorted along one axis only: each scan line is a
// straight, undistorted line across the sheet, and what changes from line to
// line is where the sheet was, its lateral position and its angle. The deskew
// takes out the constant part; the dewarp takes out the rest, as a correction
// per frame row that the resampler applies after the affine map, in the same
// single pass.
//
// The side edges, traced from corner to corner, are smoothed by a penalized
// cubic B-spline (Eilers and Marx, "Flexible smoothing with B-splines and
// penalties", Statistical Science 11, 1996), fitted by iteratively
// reweighted least squares with Tukey's biweight, so that a torn corner or
// a punched hole does not pull it. Their departure from their straight
// lines is the sideways path of the sheet at the head, and each row is
// shifted back by it.
//
// The sheet does not slide sideways without turning: it turns about a pivot
// upstream of the heads (where the rollers grip it), so its angle θ at a
// head and the slope of its sideways path there obey θ - l θ' = -(slope),
// with l the distance from the pivot to the head along the feed and θ'
// the change of θ per row (measured on a grid fed crooked on purpose: one
// pivot, 9.8 mm upstream of the back head, 22.6 mm upstream of the front
// head). So the traced edge also gives the turn of every row, θ found by
// integrating that equation from the sheet's end toward its start, and
// each row's content is tilted back about the pivot's column, the column
// whose row spacing the turn does not change. One side edge is enough when
// it is traced well over the sheet's length. On documents fed straight, the
// turn the edges predict is small and mostly noise (their text lines follow
// it only loosely), and taking it out leaves them as level as before. Where no side edge shows, the
// angles of the top and bottom edges give the sheet's turn between the
// start and the end of the feed, taken as linear along it.

import Foundation
import ScanSnapCore

public enum Dewarp {
    /// Knots of the smoothing spline are this far apart along the feed at
    /// 300 dpi (at most 40 intervals), and as many pixels apart below. On
    /// the grid fed crooked, the sheet still turned by 0.5° in its last
    /// 50 mm, which 15 mm knots smoothed away; 8 mm follows it. On sheets
    /// fed straight, closer knots also follow more of the edges' noise.
    static let knotSpacingMM = 8.0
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
    /// A correction that moves no pixel by more than this is not applied
    /// (in pixels at 300 dpi and below, where the edge points' rounding to
    /// whole pixels sets the noise; proportionally more above).
    static let negligible = 0.3
    /// A side edge must be traced over this share of the sheet's length to
    /// be used.
    static let minimumCoverage = 0.8
    /// The turn is not read from the edge in the last stretch of the sheet
    /// before its end leaves the pivot, plus this many knot spacings: there
    /// the path gets a kick that is not a turn (see `fromSides`).
    static let endMarginKnots = 2.0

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
    /// middle line (the pivot's column, or the sheet's middle; the tilt is
    /// the sheet's angle there less the deskew's), and shifted sideways by
    /// `shift`.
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

    /// The side edges that the dewarp traced well enough to use, combined.
    struct SideTrace: Sendable {
        /// The edges used: both, or the one that was traced well.
        let edges: [SheetOutline.Edge]
        /// Per frame row: the mean of the used edges' smoothed curves, less
        /// the mean of their straight lines (`column`), each the curve's
        /// least-squares line over the rows it was traced on.
        let departure: [Double]
        /// Per frame row: the mean column of the used edges' straight lines,
        /// and the slope of that line.
        let column: [Double]
        let slope: Double
        /// The rows the used edges were traced over.
        let rows: ClosedRange<Double>
        /// The row of the sheet's end (its bottom edge where the used edges
        /// run), when it is in the frame.
        let end: Double?
        /// The knot spacing of the edge curves, in rows.
        let spacing: Double
        /// Why an edge was set aside, for the details.
        let notes: [String]

        /// The side edges' angle in degrees, as `SheetOutline.angle` gives
        /// it; the deskew takes it in place of the straight lines' median.
        var angle: Double { -atan(slope) * 180 / .pi }
        var source: String { edges.count == 2 ? "side edges" : "\(edges[0].rawValue) edge" }
    }

    /// Traces the outline's own side edges: the trace from those that pass
    /// the checks, or why none can be used; both nil without a side edge of
    /// its own.
    static func traceSides(_ outline: SheetOutline?, frameHeight: Int, scale: Double) -> (trace: SideTrace?, refusal: String?) {
        guard let outline else { return (nil, nil) }
        let sides = [SheetOutline.Edge.left, .right].filter { outline.edges[$0] != nil && !outline.borrowed.contains($0) }
        guard !sides.isEmpty else { return (nil, nil) }
        // Below 300 dpi the points' rounding to whole pixels is the noise,
        // and knots as close as at 300 dpi would follow it: the spacing in
        // pixels stays (24 mm at 100 dpi).
        let spacing = knotSpacingMM / 25.4 * 300 * max(1, scale)
        var usable: [(edge: SheetOutline.Edge, line: EdgeLine, departure: [Double], rows: ClosedRange<Double>)] = []
        var reasons: [String] = []
        for edge in sides {
            let line = outline.edges[edge]!
            let points = outline.traces[edge] ?? []
            guard points.count >= minimumPoints,
                  let fit = EdgeCurve.fit(points, near: line, spacing: spacing, scale: scale) else {
                reasons.append("too few points along the \(edge.rawValue) edge (\(points.count))")
                continue
            }
            if fit.inliers < minimumPoints || Double(fit.inliers) < minimumShare * Double(points.count) {
                reasons.append("only \(fit.inliers) of \(points.count) points along the \(edge.rawValue) edge follow a smooth curve")
                continue
            }
            // Below 300 dpi the points' rounding to whole pixels sets the
            // scatter, not the edge.
            if fit.scatter > maximumScatter * max(1, scale) {
                reasons.append(String(format: "the %@ edge's points scatter by %.1f px about its curve", edge.rawValue, fit.scatter))
                continue
            }
            if fit.gap > max(spacing, 0.2 * fit.span) {
                reasons.append(String(format: "the %@ edge was not found over %.0f mm of its length", edge.rawValue,
                                      fit.gap / scale / 300 * 25.4))
                continue
            }
            // The sheet's length where this edge runs: between the top and
            // bottom edges, or the frame where it has none.
            let x = line.value(at: Double(frameHeight) / 2)
            let top = outline.edges[.top]?.value(at: x) ?? 0
            let bottom = outline.edges[.bottom]?.value(at: x) ?? Double(frameHeight)
            let coverage = fit.span / max(1, bottom - top)
            if coverage < minimumCoverage {
                reasons.append(String(format: "the %@ edge was traced over only %.0f%% of the sheet's length", edge.rawValue,
                                      100 * min(1, coverage)))
                continue
            }
            // The straight line is the curve's least-squares line over the
            // traced rows: the detector's line follows the straightest
            // part of an edge, which on a sheet that turned is not the
            // mean. Edge points are in row indices; the tables are too.
            let curve = (0..<frameHeight).map { fit.value(at: Double($0)) }
            let lo = max(0, Int(fit.t0.rounded(.up))), hi = min(frameHeight - 1, Int(fit.t0 + fit.span))
            guard lo < hi else {
                reasons.append("the \(edge.rawValue) edge lies outside the frame")
                continue
            }
            let count = Double(hi - lo + 1)
            let mt = Double(lo + hi) / 2, mc = curve[lo...hi].reduce(0, +) / count
            var stc = 0.0, stt = 0.0
            for i in lo...hi {
                stc += (Double(i) - mt) * (curve[i] - mc)
                stt += (Double(i) - mt) * (Double(i) - mt)
            }
            let slope = stc / stt
            let straight = EdgeLine(offset: mc - slope * mt, slope: slope, inliers: fit.inliers, candidates: fit.points)
            usable.append((edge, straight, (0..<frameHeight).map { curve[$0] - straight.value(at: Double($0)) },
                           fit.t0...(fit.t0 + fit.span)))
        }
        guard !usable.isEmpty else { return (nil, reasons.first) }
        if usable.count == 2 {
            // Compared where both edges were traced.
            let lo = max(0, Int(max(usable[0].rows.lowerBound, usable[1].rows.lowerBound)))
            let hi = min(frameHeight, Int(min(usable[0].rows.upperBound, usable[1].rows.upperBound)))
            let disagreement = lo < hi ? (lo..<hi).map { abs(usable[0].departure[$0] - usable[1].departure[$0]) }.max() ?? 0 : 0
            if disagreement > maximumDisagreement * scale {
                // A sheet moves as a whole, so one edge is damaged (torn,
                // folded, worn): the one that departs more from its
                // straight line, which is set aside.
                func bend(_ k: Int) -> Double {
                    (lo..<hi).reduce(0) { $0 + usable[k].departure[$1] * usable[k].departure[$1] }
                }
                let damaged = bend(0) > bend(1) ? 0 : 1
                reasons.append(String(format: "the two side edges bend differently, by up to %.1f px, and the %@ edge more",
                                      disagreement, usable[damaged].edge.rawValue))
                usable.remove(at: damaged)
            }
        }
        let n = Double(usable.count)
        let departure = (0..<frameHeight).map { i in usable.reduce(0) { $0 + $1.departure[i] } / n }
        let column = (0..<frameHeight).map { i in usable.reduce(0) { $0 + $1.line.value(at: Double(i)) } / n }
        let rows = usable.map(\.rows.lowerBound).min()!...usable.map(\.rows.upperBound).max()!
        let middle = column[frameHeight / 2]
        let end = outline.edges[.bottom].map { $0.value(at: middle) }
        let notes = reasons.map { "\($0), so it is not used" }
        return (SideTrace(edges: usable.map(\.edge), departure: departure, column: column,
                          slope: usable.reduce(0) { $0 + $1.line.slope } / n, rows: rows, end: end, spacing: spacing,
                          notes: notes), nil)
    }

    /// Why the sheet must have turned while it was fed, by more than the
    /// dewarp would correct, or nil: both side edges of its own bend alike by
    /// more than `maximumShift`, or its own top and bottom edges are more
    /// than `maximumTurn` apart. Such a page comes out crooked over part of
    /// its length, with the dewarp or without it. One sheet that slipped in
    /// the rollers bent by 18.8 px, its ends 2.17° apart; the sheets fed
    /// straight bend by up to 2.5 px, their ends up to 0.8° apart.
    public static func turnedInFeed(_ outline: SheetOutline?, frameHeight: Int, resolution: Int) -> String? {
        guard let outline else { return nil }
        let scale = Double(resolution) / 300
        if let trace = traceSides(outline, frameHeight: frameHeight, scale: scale).trace, trace.edges.count == 2 {
            let lo = max(0, Int(trace.rows.lowerBound)), hi = min(frameHeight - 1, Int(trace.rows.upperBound))
            let bend = lo < hi ? trace.departure[lo...hi].map(abs).max() ?? 0 : 0
            if bend > maximumShift * scale {
                return String(format: "its side edges bend by %.0f px", bend)
            }
        }
        if let top = outline.edges[.top], let bottom = outline.edges[.bottom],
           !outline.borrowed.contains(.top), !outline.borrowed.contains(.bottom),
           [top, bottom].allSatisfy({ Double($0.inliers) >= minimumShare * Double($0.candidates) }) {
            let apart = abs(atan(bottom.slope) - atan(top.slope)) * 180 / .pi
            if apart > maximumTurn {
                return String(format: "its top and bottom edges are %.1f° apart", apart)
            }
        }
        return nil
    }

    /// Plans the correction of one side. `outline` is the side's outline
    /// (with its traces), `ends` the top and bottom edges of a sheet as wide
    /// as the frame (when `outline` has no edges of its own), `feedScale` the
    /// scanned over the true length along the feed. `level` takes out the
    /// side edges' mean turn, for a page whose deskew did not come from
    /// them; `traced` is `traceSides` when already done.
    static func plan(outline: SheetOutline?, ends: SheetOutline?, frameWidth: Int, frameHeight: Int,
                     resolution: Int, feedScale: Double, side: Side = .front, pivot: FeedPivot = .s1300,
                     level: Bool = false, traced: (trace: SideTrace?, refusal: String?)? = nil,
                     endRule: Bool = true) -> (rows: RowMap?, result: Result) {
        let scale = Double(resolution) / 300
        let sides = traced ?? traceSides(outline, frameHeight: frameHeight, scale: scale)
        if let trace = sides.trace {
            return fromSides(trace, frameWidth: frameWidth, frameHeight: frameHeight, resolution: resolution,
                             feedScale: feedScale, side: side, pivot: pivot, level: level, endRule: endRule)
        }
        if let refusal = sides.refusal {
            return (nil, Result(outcome: .refused, source: "side edges", shift: 0, turn: 0,
                                detail: "dewarp: \(refusal), so the page is only deskewed"))
        }
        let own = outline.map { o in SheetOutline.Edge.allCases.filter { o.edges[$0] != nil && !o.borrowed.contains($0) } } ?? []
        let source = outline.flatMap { o in own.contains(.top) && own.contains(.bottom) ? o : nil } ?? ends
        if let source, let top = source.edges[.top], let bottom = source.edges[.bottom] {
            return fromEnds(top: top, bottom: bottom, frameWidth: frameWidth, frameHeight: frameHeight, scale: scale,
                            feedScale: feedScale)
        }
        return (nil, Result(outcome: .refused, source: "", shift: 0, turn: 0,
                            detail: "dewarp: no side edges, and no top and bottom edges of this side, so the page is only deskewed"))
    }

    /// From the traced side edges: each row is shifted back by the sheet's
    /// sideways path, and tilted back by the turn that the path gives
    /// through the pivot model, about the pivot's column.
    static func fromSides(_ trace: SideTrace, frameWidth: Int, frameHeight: Int, resolution: Int, feedScale k: Double,
                          side: Side, pivot: FeedPivot, level: Bool, endRule: Bool = true) -> (rows: RowMap?, result: Result) {
        let scale = Double(resolution) / 300
        let n = frameHeight
        let d = trace.departure
        // The path's slope less the straight line's, as an angle (radians,
        // in the deskew's convention): the right-hand side of the model.
        let path = (0..<n).map { i in
            let a = max(0, i - 1), b = min(n - 1, i + 1)
            return -(d[b] - d[a]) / Double(max(1, b - a))
        }
        // θ - l θ' = path, from the end toward the start; beyond the
        // traced rows the path's slope is constant, and so is θ.
        let l = pivot.distance(side) * Double(resolution) / 25.4 * k
        // When the sheet's end leaves the pivot, its path gets a kick that
        // nothing turns back (on the grid, a change of slope by 0.2 to 0.6°
        // some 250 to 300 rows before a front's end), and the model would
        // read it as a turn that reaches back two to three pivot distances.
        // So the turn is read only up to a cut that far before the end,
        // and held after it; the shift keeps the whole path, which is real
        // movement. At the cut the angle is not known: the solution from
        // any start there, plus c exp((y - cut) / l), solves the equation
        // too, and c makes the angle smoothest (least squares on its second
        // differences) over the last five pivot distances before the cut.
        let lo = max(0, Int(trace.rows.lowerBound))
        var cut = n - 1
        if endRule, l > 0, let end = trace.end, end < Double(n) {
            cut = max(0, min(n - 1, Int((end - l - endMarginKnots * trace.spacing).rounded())))
        }
        var turn = path
        if l > 0 {
            let a = 1 - exp(-1 / l)
            for i in cut..<n { turn[i] = path[cut] }
            for i in stride(from: cut - 1, through: 0, by: -1) { turn[i] = a * path[i] + (1 - a) * turn[i + 1] }
        }
        if cut < n - 1 {
            if cut - lo < Int(2 * l) {
                // Too short a stretch before the cut to tell a turn from the
                // start of the feed: no turn.
                turn = [Double](repeating: 0, count: n)
            } else {
                let h = (0..<n).map { $0 <= cut ? exp(Double($0 - cut) / l) : 1 }
                let first = max(lo, cut - Int(5 * l))
                var num = 0.0, den = 0.0
                for i in (first + 1)..<cut {
                    let dt = turn[i - 1] - 2 * turn[i] + turn[i + 1], dh = h[i - 1] - 2 * h[i] + h[i + 1]
                    num += dt * dh
                    den += dh * dh
                }
                if den > 0 {
                    let c = num / den
                    turn = zip(turn, h).map { $0 - c * $1 }
                }
            }
        }
        if level {
            let lo = max(0, Int(trace.rows.lowerBound)), hi = min(n, Int(trace.rows.upperBound) + 1)
            if lo < hi {
                let mean = turn[lo..<hi].reduce(0, +) / Double(hi - lo)
                turn = turn.map { $0 - mean }
            }
        }
        // A turn of the sheet by Δθ tilts a row by k tan(k Δθ) in frame rows
        // per column (the deskew's angle leaves out the feed scale).
        let tilt = turn.map { k * k * $0 }
        let middle = pivot.column(side, frameWidth: frameWidth, resolution: resolution)
        // The affine map puts the edge on its straight line at the row the
        // tilt moves it from: the shift makes up the difference.
        let shift = (0..<n).map { i in d[i] + trace.slope * tilt[i] * (trace.column[i] - middle) }
        func refuse(_ why: String) -> (RowMap?, Result) {
            (nil, Result(outcome: .refused, source: trace.source, shift: 0, turn: 0, detail: "dewarp: \(why), so the page is only deskewed"))
        }
        let halfWidth = max(abs(middle), abs(Double(frameWidth) - middle))
        return finish(shift: shift, tilt: tilt, feedScale: k, middle: middle, middleSlope: 0, halfWidth: halfWidth,
                      scale: scale, source: trace.source, notes: trace.notes,
                      measured: max(0, Int(trace.rows.lowerBound))..<min(n, Int(trace.rows.upperBound) + 1), refuse: refuse)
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
                      source: String(format: "%@, %.2f° apart", source, apart), notes: [], refuse: refuse)
    }

    /// The row map, unless it is implausible or moves nothing.
    static func finish(shift: [Double], tilt: [Double], feedScale k: Double, middle: Double, middleSlope: Double,
                       halfWidth: Double, scale: Double, source: String, notes: [String], measured: Range<Int>? = nil,
                       refuse: (String) -> (RowMap?, Result)) -> (rows: RowMap?, result: Result) {
        let notes = notes.map { "; " + $0 }.joined()
        guard shift.count >= 2 else { return refuse("the frame is too short") }
        // Judged where the edges were measured: beyond, the tables only
        // continue them.
        let rows = measured.flatMap { $0.isEmpty ? nil : $0 } ?? 0..<shift.count
        let largestShift = shift[rows].map(abs).max() ?? 0
        let largestTilt = tilt.isEmpty ? 0 : tilt[rows].map(abs).max() ?? 0
        let turn = atan(largestTilt / k) * 180 / .pi
        if largestShift > maximumShift * scale {
            return refuse(String(format: "the %@ bend by %.1f px, more than a feed plausibly gives", source, largestShift))
        }
        if turn > maximumTurn {
            return refuse(String(format: "the %@ turn by %.2f°, more than a feed plausibly gives", source, turn))
        }
        let moved = max(largestShift, largestTilt * halfWidth)
        if moved < negligible * max(1, scale) {
            return (nil, Result(outcome: .straight, source: source, shift: largestShift, turn: turn,
                                detail: String(format: "dewarp: by the %@, no row moves by more than %.2f px, so nothing is corrected",
                                               source, moved) + notes))
        }
        var parts: [String] = []
        if largestShift >= negligible * max(1, scale) { parts.append(String(format: "shifted by up to %.1f px", largestShift)) }
        if largestTilt * halfWidth >= negligible * max(1, scale) { parts.append(String(format: "turned by up to %.2f°", turn)) }
        let detail = "dewarp: by the \(source), rows " + parts.joined(separator: " and ") + notes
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
        let intervals = max(2, min(40, Int((span / spacing).rounded())))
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

/// Where the feed turns the sheet: a pivot upstream of the heads, at a
/// column off the sensor's middle. Built-in values for the S1300, measured
/// on a grid fed crooked on purpose; `geometry.toml` can override them.
public struct FeedPivot: Equatable, Sendable {
    /// From the pivot to the back head along the feed, and from the back
    /// head to the front head (the front head scans each row later), in
    /// millimeters.
    public var distanceMM: Double
    public var headDistanceMM: Double
    /// The pivot's column, in millimeters right of the sensor's middle as
    /// the front head sees it (the back head's frame is mirrored).
    public var offsetMM: Double

    public init(distanceMM: Double = 9.8, headDistanceMM: Double = 12.8, offsetMM: Double = 11) {
        self.distanceMM = distanceMM
        self.headDistanceMM = headDistanceMM
        self.offsetMM = offsetMM
    }

    public static let s1300 = FeedPivot()

    /// From the pivot to the head that scans `side`, in millimeters.
    public func distance(_ side: Side) -> Double { side == .back ? distanceMM : distanceMM + headDistanceMM }

    /// The pivot's column on `side`'s frame.
    public func column(_ side: Side, frameWidth: Int, resolution: Int) -> Double {
        Double(frameWidth) / 2 + (side == .front ? 1 : -1) * offsetMM * Double(resolution) / 25.4
    }
}
