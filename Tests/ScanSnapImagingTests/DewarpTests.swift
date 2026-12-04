// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

/// A synthetic frame at 100 dpi of a letter sheet (850 x 1100 px) on the
/// gray backing, turned by `theta` and sheared by `shear` as in
/// GeometryTests, and fed unevenly: at frame row y the sheet sits `shift(y)`
/// pixels to the right, and its content is tilted by the slope `turn(y)`
/// about the column `pivot` (the frame's middle by default). The sheet carries dark vertical lines at
/// `columns` and horizontal ones at `rows` (sheet pixels, 2 px wide).
/// `notch(v)` cuts the right edge inward at sheet row v.
private func fedFrame(theta: Double = 0.4, shear: Double = 0, width: Int = 900, height: Int = 1250,
                      shift: (Double) -> Double = { _ in 0 }, turn: (Double) -> Double = { _ in 0 }, pivot: Double? = nil,
                      notch: (Double) -> Double = { _ in 0 }) -> RasterPage {
    let pivot = pivot ?? Double(width) / 2
    let sheetW = 850.0, sheetH = 1100.0
    let phi = -shear * .pi / 180
    let inverse = (Matrix2(a: 1, b: -tan(phi), c: 0, d: 1) * Matrix2.rotation(degrees: theta)).inverse
    let center = SIMD2(Double(width) / 2, 60 + sheetH / 2)
    var pixels = [UInt8](repeating: 0, count: width * height * 3)
    func sample(_ x: Double, _ y: Double) -> Double {
        let a = SIMD2(x - shift(y), y - turn(y) * (x - pivot))
        let q = inverse * (a - center) + SIMD2(sheetW / 2, sheetH / 2)
        let outside = max(-q.x, q.x - (sheetW - notch(q.y)), -q.y, q.y - sheetH)
        if outside > 2 { return 180 }
        if outside > 0 { return 110 }
        if fedColumns.contains(where: { abs(q.x - $0) < 1 }) || fedRows.contains(where: { abs(q.y - $0) < 1 }) { return 40 }
        return 230
    }
    for y in 0..<height {
        for x in 0..<width {
            var sum = 0.0
            for (dx, dy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] { sum += sample(Double(x) + dx, Double(y) + dy) }
            let value = UInt8((sum / 4).rounded())
            let i = (y * width + x) * 3
            pixels[i] = value
            pixels[i + 1] = value
            pixels[i + 2] = value
        }
    }
    return RasterPage(kind: .rgb, width: width, height: height, resolution: 100, pixels: pixels)
}

private let fedColumns = [150.0, 425, 700]
private let fedRows = [200.0, 450, 700, 950]

/// A feed under the pivot model at 100 dpi (feed scale 1): the sheet's
/// angle at frame row y, less its mean, is `delta(y)` radians, and its
/// sideways path follows from it, path' = -(Δ - l Δ') with l the distance
/// from the pivot to the front head. The row's content turns about the
/// pivot's column.
private struct PivotFeed {
    let shift: [Double]
    let delta: @Sendable (Double) -> Double

    init(height: Int = 1250, _ delta: @escaping @Sendable (Double) -> Double) {
        self.delta = delta
        let l = FeedPivot.s1300.distance(.front) * 100 / 25.4
        var integral = 0.0
        shift = (0..<(height + 1)).map { y in
            defer { integral += delta(Double(y) + 0.5) }
            return -integral + l * delta(Double(y))
        }
    }

    func path(_ y: Double) -> Double { shift[min(shift.count - 1, max(0, Int(y.rounded())))] }
    static let column = 450 + FeedPivot.s1300.offsetMM * 100 / 25.4
}

/// A turn of 0.4° and back over the first two thirds of the sheet. (The
/// dewarp does not read the turn from the last stretch before the sheet's
/// end leaves the pivot, where a real feed kicks the path.)
private let turning = PivotFeed { y in 0.4 * .pi / 180 * sin(.pi * min(1, max(0, (y - 60) / 740))) }

private func settings(dewarp: Bool, crop: Bool = true) throws -> Settings.Page {
    var page = try defaultPage()
    page.rotate = .degrees(0)
    page.rotateBack = .degrees(0)
    page.dewarp = dewarp
    page.crop = crop
    return page
}

private func plan(_ raw: RasterPage, _ page: Settings.Page, calibration: GeometryCalibration = .none) throws -> PageGeometry {
    let outline = try #require(SheetDetector.detect(raw, side: .front, traceSides: page.deskew != .off || page.dewarp))
    return GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front, settings: page,
                                resolution: raw.resolution, calibration: calibration)
}

/// The centers of a dark line on `page` near `at`, across its length: per
/// row for a vertical line, per column for a horizontal one, over `along`.
private func centers(_ page: RasterPage, vertical: Bool, at: Double, along: StrideTo<Int>) -> [(Double, Double)] {
    along.compactMap { t in
        var sum = 0.0, weight = 0.0
        for k in Int(at) - 8...Int(at) + 8 {
            let (x, y) = vertical ? (k, t) : (t, k)
            guard x >= 0, x < page.width, y >= 0, y < page.height else { continue }
            let w = max(0, 200 - Double(page.pixels[(y * page.width + x) * page.components]))
            sum += w * Double(k)
            weight += w
        }
        return weight > 0 ? (Double(t), sum / weight) : nil
    }
}

/// A least-squares line through `points`: its slope, and the largest
/// departure of a point from it.
private func straightness(_ points: [(Double, Double)]) -> (slope: Double, departure: Double) {
    let n = Double(points.count)
    let mt = points.reduce(0) { $0 + $1.0 } / n, mp = points.reduce(0) { $0 + $1.1 } / n
    let slope = points.reduce(0) { $0 + ($1.0 - mt) * ($1.1 - mp) } / points.reduce(0) { $0 + ($1.0 - mt) * ($1.0 - mt) }
    return (slope, points.map { abs($0.1 - mp - slope * ($0.0 - mt)) }.max() ?? 0)
}

/// How far from straight the vertical lines are, and how much the slopes of
/// the horizontal lines differ, in degrees, on an output page that shows
/// the sheet at its own coordinates.
private func lines(_ page: RasterPage) -> (vertical: Double, horizontal: Double, slopes: Double) {
    // Away from where the lines cross.
    func clear(_ points: [(Double, Double)], of others: [Double]) -> [(Double, Double)] {
        points.filter { p in others.allSatisfy { abs(p.0 - $0) > 10 } }
    }
    let vertical = fedColumns.map {
        straightness(clear(centers(page, vertical: true, at: $0, along: stride(from: 40, to: 1060, by: 2)), of: fedRows)).departure
    }
    let horizontal = fedRows.map {
        straightness(clear(centers(page, vertical: false, at: $0, along: stride(from: 40, to: 810, by: 2)), of: fedColumns))
    }
    let slopes = horizontal.map { atan($0.slope) * 180 / .pi }
    return (vertical.max()!, horizontal.map(\.departure).max()!, slopes.max()! - slopes.min()!)
}

@Suite struct DewarpCorrection {
    @Test func straightensASheetThatTurnedAsItWasFed() throws {
        let raw = fedFrame(turning, shear: 0.3)
        let calibration = GeometryCalibration(shearFront: 0.3)
        let plain = Resampler.resample(raw, try plan(raw, try settings(dewarp: false), calibration: calibration))
        let geometry = try plan(raw, try settings(dewarp: true), calibration: calibration)
        let result = try #require(geometry.dewarp)
        #expect(result.outcome == .corrected && result.source == "side edges", "\(result.detail)")
        #expect(geometry.snapped == "letter" && geometry.width == 850 && geometry.height == 1100)
        let before = lines(plain), after = lines(Resampler.resample(raw, geometry))
        #expect(before.vertical > 0.6 && before.slopes > 0.15, "\(before)")
        #expect(after.vertical < 0.5, "\(after)")
        #expect(after.horizontal < 0.5 && after.slopes < 0.1, "\(after)")

        // The edges, on the whole frame deskewed.
        let frameBefore = residualBend(Resampler.resample(raw, try plan(raw, try settings(dewarp: false, crop: false),
                                                                         calibration: calibration)), side: .front, stretchMM: 25)
        let frameAfter = residualBend(Resampler.resample(raw, try plan(raw, try settings(dewarp: true, crop: false),
                                                                        calibration: calibration)), side: .front, stretchMM: 25)
        #expect(frameBefore.count == 2 && frameAfter.count == 2)
        #expect(frameBefore.values.min()! > 0.45, "\(frameBefore)")
        #expect(frameAfter.values.max()! < 0.5, "\(frameBefore) -> \(frameAfter)")
    }

    @Test func theDetailsSayWhatTheDewarpDid() throws {
        let processor = PageProcessor(page: try settings(dewarp: true), calibration: .none, orientation: nil)
        let prepared = processor.prepare(fedFrame(turning), side: .front)
        #expect(prepared.details.contains { $0.hasPrefix("dewarp: by the side edges, rows shifted by up to") }, "\(prepared.details)")
        // The orientation preview and the edge cleanup see the same map.
        #expect(prepared.geometry.scaled(by: 0.5).rows != nil)
    }

    @Test func aStraightSheetComesOutAsWithoutTheDewarp() throws {
        let raw = fedFrame()
        let geometry = try plan(raw, try settings(dewarp: true))
        #expect(geometry.dewarp?.outcome == .straight, "\(geometry.dewarp?.detail ?? "")")
        #expect(geometry.rows == nil)
        #expect(Resampler.resample(raw, geometry).pixels == Resampler.resample(raw, try plan(raw, try settings(dewarp: false))).pixels)
    }

    /// A sheet as wide as the frame: the turn between its top and bottom
    /// edges, spread along the feed.
    @Test func withoutSideEdgesTheTopAndBottomEdgesGiveTheTurn() throws {
        let rate = 0.25 * .pi / 180 / 1100
        let raw = fedFrame(theta: 0.2, width: 800, turn: { y in rate * (y - 610) })
        #expect(SheetDetector.detect(raw, side: .front) == nil)
        func prepared(_ dewarp: Bool) throws -> PreparedSide {
            try PageProcessor(page: settings(dewarp: dewarp), calibration: .none, orientation: nil).prepare(raw, side: .front)
        }
        let plain = try prepared(false), dewarped = try prepared(true)
        let result = try #require(dewarped.geometry.dewarp)
        #expect(result.outcome == .corrected && result.source.hasPrefix("top and bottom edges"), "\(result.detail)")
        #expect(dewarped.details.contains { $0.hasPrefix("dewarp: by the top and bottom edges, 0.2") }, "\(dewarped.details)")
        // The frame is not cropped: the sheet's rows sit 60 px down and its
        // columns 25 px to the left.
        func slopes(_ page: RasterPage) -> Double {
            let angles = fedRows.map { r in
                atan(straightness(centers(page, vertical: false, at: r + 60, along: stride(from: 40, to: 760, by: 2))).slope) * 180 / .pi
            }
            return angles.max()! - angles.min()!
        }
        #expect(slopes(plain.tones) > 0.12, "\(slopes(plain.tones))")
        #expect(slopes(dewarped.tones) < 0.04, "\(slopes(dewarped.tones))")
    }
}

@Suite struct DewarpGuard {
    /// A notch in one edge is not a movement of the sheet: the other edge
    /// does not show it, so the notched edge is set aside and nothing moves.
    @Test func aNotchedEdgeMovesNothing() throws {
        let raw = fedFrame(notch: { v in v > 400 && v < 750 ? 2.5 : 0 })
        let geometry = try plan(raw, try settings(dewarp: true))
        let result = try #require(geometry.dewarp)
        #expect(result.outcome != .corrected || result.shift < 0.5, "\(result.detail)")
        #expect(result.source == "left edge" && result.detail.hasSuffix("and the right edge more, so it is not used"),
                "\(result.detail)")
        #expect(lines(Resampler.resample(raw, geometry)).vertical < 0.5)
    }

    @Test func aBendLargerThanAFeedGivesIsRefused() throws {
        let raw = fedFrame(shift: { y in 4 * sin(2 * .pi * (y - 60) / 1100) })
        let geometry = try plan(raw, try settings(dewarp: true))
        let result = try #require(geometry.dewarp)
        #expect(result.outcome == .refused && geometry.rows == nil)
        #expect(result.detail.contains("more than a feed plausibly gives") && result.detail.hasSuffix("so the page is only deskewed"),
                "\(result.detail)")
        #expect(Resampler.resample(raw, geometry).pixels == Resampler.resample(raw, try plan(raw, try settings(dewarp: false))).pixels)
    }

    /// A sheet that bent more than the dewarp corrects is reported, with the
    /// dewarp off as well, so that it can be scanned again; a sheet that
    /// turned within the dewarp's limits, a straight one, and one with a
    /// notched edge are not.
    @Test func aSheetThatTurnedInTheFeedIsReported() throws {
        let bent = fedFrame(shift: { y in 4 * sin(2 * .pi * (y - 60) / 1100) })
        for dewarp in [false, true] {
            let turned = try plan(bent, try settings(dewarp: dewarp)).turnedInFeed
            #expect(turned?.hasPrefix("its side edges bend by ") == true, "\(turned ?? "nil")")
        }
        for raw in [fedFrame(turning), fedFrame(), fedFrame(notch: { v in v > 400 && v < 750 ? 2.5 : 0 })] {
            #expect(try plan(raw, try settings(dewarp: false)).turnedInFeed == nil)
        }
    }

    /// The sheet runs off the frame's right side: its left edge is enough.
    @Test func oneSideEdgeIsEnough() throws {
        let raw = fedFrame(turning, width: 870, offset: 30)
        let outline = try #require(SheetDetector.detect(raw, side: .front, traceSides: true))
        #expect(outline.edges[.left] != nil && outline.edges[.right] == nil)
        let geometry = try plan(raw, try settings(dewarp: true))
        #expect(geometry.dewarp?.outcome == .corrected && geometry.rows?.tilt.isEmpty == false)
        #expect(geometry.dewarp?.detail.hasPrefix("dewarp: by the left edge, rows shifted by up to") == true,
                "\(geometry.dewarp?.detail ?? "")")
        #expect(geometry.angleSource == "one side edge")
    }

    /// An edge that cannot be used is set aside, and the other one goes on.
    @Test func tooFewPointsAreSetAside() throws {
        var outline = try #require(SheetDetector.detect(fedFrame(turning), side: .front, traceSides: true))
        outline.traces[.right] = Array(outline.traces[.right]!.prefix(30))
        var (rows, result) = Dewarp.plan(outline: outline, ends: nil, frameWidth: 900, frameHeight: 1250, resolution: 100, feedScale: 1)
        #expect(rows != nil && result.outcome == .corrected && result.source == "left edge")
        #expect(result.detail.hasSuffix("; too few points along the right edge (30), so it is not used"), "\(result.detail)")
        outline.traces[.left] = Array(outline.traces[.left]!.prefix(30))
        (rows, result) = Dewarp.plan(outline: outline, ends: nil, frameWidth: 900, frameHeight: 1250, resolution: 100, feedScale: 1)
        #expect(rows == nil && result.outcome == .refused)
        #expect(result.detail == "dewarp: too few points along the left edge (30), so the page is only deskewed")
    }

    /// An edge traced over a part of the sheet only is set aside.
    @Test func anEdgeTracedOverPartOfTheSheetIsSetAside() throws {
        var outline = try #require(SheetDetector.detect(fedFrame(turning), side: .front, traceSides: true))
        outline.traces[.right] = outline.traces[.right]!.filter { $0.x < 600 }
        let (rows, result) = Dewarp.plan(outline: outline, ends: nil, frameWidth: 900, frameHeight: 1250, resolution: 100, feedScale: 1)
        #expect(rows != nil && result.source == "left edge")
        #expect(result.detail.contains("the right edge was traced over only 4"), "\(result.detail)")
    }

    @Test func topAndBottomEdgesTooFarApartAreRefused() throws {
        let rate = 0.6 * .pi / 180 / 1100
        let raw = fedFrame(width: 800, turn: { y in rate * (y - 610) })
        let ends = try #require(SheetDetector.ends(raw, side: .front))
        let (rows, result) = Dewarp.plan(outline: nil, ends: ends, frameWidth: raw.width, frameHeight: raw.height,
                                         resolution: 100, feedScale: 1)
        #expect(rows == nil && result.outcome == .refused)
        #expect(result.detail.hasPrefix("dewarp: the top and bottom edges are 0.6"), "\(result.detail)")
    }

    @Test func offByDefault() throws {
        let raw = fedFrame(turning)
        let geometry = try plan(raw, try settings(dewarp: false))
        #expect(geometry.dewarp == nil && geometry.rows == nil)
        #expect(SheetDetector.detect(raw, side: .front)?.traces.isEmpty == true)
    }
}

private func fedFrame(_ feed: PivotFeed, width: Int = 900, offset: Double = 0, shear: Double = 0) -> RasterPage {
    fedFrame(shear: shear, width: width, shift: { feed.path($0) + offset }, turn: feed.delta,
             pivot: PivotFeed.column + Double(width - 900) / 2)
}
