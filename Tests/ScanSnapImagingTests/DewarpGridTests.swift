// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The dewarp against a printed millimeter grid: the positions of its lines
// and of the sheet's edges in the raw frames (Tests/Fixtures/grid, made by
// Calibration/grid/analyze.py --fixture), once fed straight (five sheets)
// and once pulled in crooked on purpose, so that the sheet turned by 1°
// during the feed and back. The outline is rebuilt from the measured edges,
// the dewarp planned from it, and every measured grid point taken back
// through the row map: what is left is how far the lines are from one
// affine map, which the deskew and crop then take out.

import Foundation
import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

private struct GridFrame: Decodable {
    /// The printed side this head saw, "A" or "B".
    let side: String
    let rows: [Double?]
    let columns: [Double?]
    /// Column of the line i mm from the print's left at each of `rows`,
    /// and row of the line j mm from its top at each of `columns`.
    let along: [String: [Double?]]
    let across: [String: [Double?]]
    let left: [Double?]
    let right: [Double?]
    let top: [Double?]
    let bottom: [Double?]
}

private struct GridFixture: Decodable {
    let frames: [String: GridFrame]

    static func load(_ name: String) throws -> GridFixture {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/grid/\(name)")
        return try JSONDecoder().decode(GridFixture.self, from: Data(contentsOf: url))
    }
}

private let frameWidth = 2592
private let calibration = GeometryCalibration(shearFront: 0.19, shearBack: -0.06, feedScale: 1.009)

/// Points `(t, position)` where both are known.
private func pairs(_ t: [Double?], _ v: [Double?]) -> [SIMD2<Double>] {
    zip(t, v).compactMap { a, b in a.flatMap { a in b.map { SIMD2(a, $0) } } }
}

/// The outline the detector would give, from the measured edges.
private func outline(_ f: GridFrame, height: Int) throws -> SheetOutline {
    var edges: [SheetOutline.Edge: EdgeLine] = [:]
    var traces: [SheetOutline.Edge: [SIMD2<Double>]] = [:]
    for (edge, values, t) in [(SheetOutline.Edge.left, f.left, f.rows), (.right, f.right, f.rows), (.top, f.top, f.columns),
                              (.bottom, f.bottom, f.columns)] {
        let points = pairs(t, values)
        guard points.count >= 10, var line = SheetDetector.fitLine(points.map { ($0.x, $0.y) }, tolerance: 1.5) else { continue }
        line.points = points
        edges[edge] = line
        if edge == .left || edge == .right { traces[edge] = points }
    }
    var outline = SheetOutline(width: frameWidth, height: height, backing: 120, paper: 230, edges: edges)
    outline.traces = traces
    return outline
}

private struct Fit {
    /// Root mean square and largest residual of the columns of the lines
    /// along the feed and of the rows of the lines across it, against one
    /// affine map each, over the lines 20 to 200 mm from the top for those
    /// across.
    let columns: (rms: Double, max: Double)
    let rows: (rms: Double, max: Double)
    /// The angle of the lines across, as the deskew measures angles, per
    /// line from 20 to 200 mm, in degrees.
    let angles: [Double]
    /// The same for every line across, by its millimeter.
    let lineAngles: [Int: Double]

    /// How far the angles of the lines from 10 to 240 mm depart from the
    /// median of those from 20 to 200, root mean square, and the largest
    /// departure of the lines from 210 mm on.
    var turnError: (rms: Double, end: Double) {
        let middle = lineAngles.filter { (20...200).contains($0.key) }.map(\.value).sorted()
        let m = middle[middle.count / 2]
        let all = lineAngles.filter { (10...240).contains($0.key) }.map { $0.value - m }
        let end = lineAngles.filter { $0.key >= 210 }.map { abs($0.value - m) }
        return ((all.reduce(0) { $0 + $1 * $1 } / Double(all.count)).squareRoot(), end.max() ?? 0)
    }
}

/// Least squares `value = a + b * index + c * t`; the residuals.
private func residuals(_ samples: [(index: Double, t: Double, value: Double)]) -> [Double] {
    var m = [Double](repeating: 0, count: 9), r = [Double](repeating: 0, count: 3)
    for s in samples {
        let v = [1, s.index, s.t]
        for i in 0..<3 {
            r[i] += v[i] * s.value
            for j in 0..<3 { m[i * 3 + j] += v[i] * v[j] }
        }
    }
    let c = EdgeCurve.solve(m, r, 3)!
    return samples.map { $0.value - c[0] - c[1] * $0.index - c[2] * $0.t }
}

private func measure(_ f: GridFrame, through map: (SIMD2<Double>) -> SIMD2<Double>) -> Fit {
    var along: [(Double, Double, Double)] = [], across: [(Double, Double, Double)] = []
    var angles: [Double] = []
    var lineAngles: [Int: Double] = [:]
    for (key, values) in f.along {
        for p in pairs(f.rows, values) {
            let q = map(SIMD2(p.y, p.x))
            along.append((Double(key)!, q.y, q.x))
        }
    }
    for (key, values) in f.across {
        let points = pairs(f.columns, values).map { map(SIMD2($0.x, $0.y)) }
        guard points.count >= 10, let line = SheetDetector.fitLine(points.map { ($0.x, $0.y) }, tolerance: 50) else { continue }
        lineAngles[Int(key)!] = atan(line.slope) * 180 / .pi
        guard (20...200).contains(Int(key)!) else { continue }
        across += points.map { (Double(key)!, $0.x, $0.y) }
        angles.append(atan(line.slope) * 180 / .pi)
    }
    func stats(_ r: [Double]) -> (Double, Double) {
        ((r.reduce(0) { $0 + $1 * $1 } / Double(r.count)).squareRoot(), r.map(abs).max()!)
    }
    return Fit(columns: stats(residuals(along)), rows: stats(residuals(across)), angles: angles, lineAngles: lineAngles)
}

/// The frame position the row map sends `p` to, inverted: the position
/// before the map, for a measured frame position `f`.
private func inverse(_ rows: Dewarp.RowMap) -> (SIMD2<Double>) -> SIMD2<Double> {
    { f in
        var p = f
        for _ in 0..<8 { p += f - rows.apply(p) }
        return p
    }
}

private struct Outcome {
    let before: Fit
    let after: Fit
    let result: Dewarp.Result
    /// The angle the deskew takes, in degrees.
    let deskew: Double
    let edges: [SheetOutline.Edge]
}

private func dewarp(_ f: GridFrame, side: Side, endRule: Bool = true) throws -> Outcome {
    let height = Int((f.bottom.compactMap { $0 }.max() ?? 3300) + 120)
    let outline = try outline(f, height: height)
    let traced = Dewarp.traceSides(outline, frameHeight: height, scale: 1)
    let trace = try #require(traced.trace, "\(traced.refusal ?? "")")
    let (rows, result) = Dewarp.plan(outline: outline, ends: nil, frameWidth: frameWidth, frameHeight: height, resolution: 300,
                                     feedScale: calibration.feedScale!, side: side, pivot: calibration.pivot, traced: traced,
                                     endRule: endRule)
    let after = rows.map { measure(f, through: inverse($0)) } ?? measure(f) { $0 }
    return Outcome(before: measure(f) { $0 }, after: after, result: result,
                   deskew: trace.angle + calibration.shear(side), edges: trace.edges)
}

private func report(_ name: String, _ o: Outcome) {
    func fit(_ f: Fit) -> String {
        let mean = f.angles.reduce(0, +) / Double(f.angles.count)
        return String(format: "columns %.2f (max %.1f) px, rows %.2f (max %.1f) px, lines across %+.3f° ± %.3f° (range %.2f°), "
                      + "turn error %.3f° rms, %.2f° from 210 mm",
                      f.columns.rms, f.columns.max, f.rows.rms, f.rows.max, mean - o.deskew,
                      (f.angles.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(f.angles.count)).squareRoot(),
                      f.angles.max()! - f.angles.min()!, f.turnError.rms, f.turnError.end)
    }
    FileHandle.standardError.write(Data("""
        \(name) by \(o.edges.map(\.rawValue).joined(separator: "+")): \(o.result.detail)
          before: \(fit(o.before))
          after:  \(fit(o.after))

        """.utf8))
}

@Suite struct DewarpGrid {
    /// The sheet pulled in crooked: one side edge leaves the frame, so each
    /// side goes by the other, and the dewarp straightens the lines and
    /// levels those across to the deskew's angle.
    @Test func aSheetThatTurnedDuringTheFeed() throws {
        let fixture = try GridFixture.load("grid-lines-warped-fixture.json")
        let straight = try GridFixture.load("grid-lines-fixture.json")
        for (name, side, edge) in [("sheet-001-front", Side.front, SheetOutline.Edge.right), ("sheet-001-back", .back, .left)] {
            let frame = try #require(fixture.frames[name])
            let o = try dewarp(frame, side: side)
            report(name, o)
            #expect(o.edges == [edge])
            #expect(o.result.outcome == .corrected, "\(o.result.detail)")
            #expect(o.result.detail.hasSuffix("so it is not used"), "\(o.result.detail)")
            #expect(o.before.columns.rms > 2.5 && o.before.rows.rms > 3.5, "\(o.before)")
            #expect(o.after.columns.rms < 0.9 && o.after.rows.rms < 1, "\(o.after)")
            // Level with the deskew's angle as on the straight feeds of the
            // same head and printed side, which differ by the print's own
            // squareness.
            func level(_ o: Outcome) -> Double { o.after.angles.reduce(0, +) / Double(o.after.angles.count) - o.deskew }
            let references = try straight.frames.filter { $0.key.hasSuffix(side.rawValue) && $0.value.side == frame.side }
                .map { try level(dewarp($0.value, side: side)) }
            #expect(references.count >= 2)
            let reference = references.reduce(0, +) / Double(references.count)
            #expect(abs(level(o) - reference) < 0.08, "\(level(o)) against \(reference)")
            #expect(o.after.angles.max()! - o.after.angles.min()! < 0.3, "\(o.after.angles)")
            // The kick as the sheet's end leaves the pivot is not a turn.
            let without = try dewarp(frame, side: side, endRule: false)
            FileHandle.standardError.write(Data(String(format: "%@ without the end rule: turn error %.3f° rms, %.2f° from 210 mm\n",
                                                       name, without.after.turnError.rms, without.after.turnError.end).utf8))
            FileHandle.standardError.write(Data(String(format: "%@ with the end rule: %.3f° rms, %.3f° from 210 mm\n", name,
                                                       o.after.turnError.rms, o.after.turnError.end).utf8))
            #expect(o.after.turnError.end < 0.15, "\(o.after.turnError)")
        }
    }

    /// A sheet fed straight comes out no worse.
    @Test func sheetsFedStraight() throws {
        let fixture = try GridFixture.load("grid-lines-fixture.json")
        for name in fixture.frames.keys.sorted() {
            let side: Side = name.hasSuffix("front") ? .front : .back
            let o = try dewarp(try #require(fixture.frames[name]), side: side)
            report(name, o)
            #expect(o.edges.count == 2)
            #expect(o.after.columns.rms <= o.before.columns.rms + 0.1 && o.after.rows.rms <= o.before.rows.rms + 0.1,
                    "\(name): \(o.before) -> \(o.after)")
            let angles = o.after.angles
            #expect(angles.max()! - angles.min()! <= o.before.angles.max()! - o.before.angles.min()! + 0.06,
                    "\(name): \(o.before.angles.max()! - o.before.angles.min()!) -> \(angles.max()! - angles.min()!)")
            let without = try dewarp(try #require(fixture.frames[name]), side: side, endRule: false)
            FileHandle.standardError.write(Data(String(format: "%@ without the end rule: turn error %.3f° rms, %.2f° from 210 mm\n",
                                                       name, without.after.turnError.rms, without.after.turnError.end).utf8))
            #expect(o.after.turnError.rms <= without.after.turnError.rms + 0.01, "\(name): \(without.after.turnError) -> \(o.after.turnError)")
        }
    }
}
