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
/// about the frame's middle column. The sheet carries dark vertical lines at
/// `columns` and horizontal ones at `rows` (sheet pixels, 2 px wide).
/// `notch(v)` cuts the right edge inward at sheet row v.
private func fedFrame(theta: Double = 0.4, shear: Double = 0, width: Int = 900, height: Int = 1250,
                      shift: (Double) -> Double = { _ in 0 }, turn: (Double) -> Double = { _ in 0 },
                      notch: (Double) -> Double = { _ in 0 }) -> RasterPage {
    let sheetW = 850.0, sheetH = 1100.0
    let phi = -shear * .pi / 180
    let inverse = (Matrix2(a: 1, b: -tan(phi), c: 0, d: 1) * Matrix2.rotation(degrees: theta)).inverse
    let center = SIMD2(Double(width) / 2, 60 + sheetH / 2)
    var pixels = [UInt8](repeating: 0, count: width * height * 3)
    func sample(_ x: Double, _ y: Double) -> Double {
        let a = SIMD2(x - shift(y), y - turn(y) * (x - Double(width) / 2))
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

/// The sideways drift at the start of the feed and a slow bend, 2.2 px at
/// most (6.6 px at 300 dpi).
private func drift(_ y: Double) -> Double { 1.4 * exp(-max(0, y - 60) / 70) + 0.8 * sin(2 * .pi * (y - 60) / 900) }

private func settings(dewarp: Bool, crop: Bool = true) throws -> Settings.Page {
    var page = try defaultPage()
    page.rotate = .degrees(0)
    page.rotateBack = .degrees(0)
    page.dewarp = dewarp
    page.crop = crop
    return page
}

private func plan(_ raw: RasterPage, _ page: Settings.Page, calibration: GeometryCalibration = .none) throws -> PageGeometry {
    let outline = try #require(SheetDetector.detect(raw, side: .front, traceSides: page.dewarp))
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
    @Test func straightensASheetThatDriftedAndBent() throws {
        let raw = fedFrame(shear: 0.3, shift: drift)
        let calibration = GeometryCalibration(shearFront: 0.3)
        let plain = Resampler.resample(raw, try plan(raw, try settings(dewarp: false), calibration: calibration))
        let geometry = try plan(raw, try settings(dewarp: true), calibration: calibration)
        let result = try #require(geometry.dewarp)
        #expect(result.outcome == .corrected && result.source == "side edges", "\(result.detail)")
        #expect(abs(result.shift - 2.2) < 0.5, "\(result.shift)")
        #expect(geometry.snapped == "letter" && geometry.width == 850 && geometry.height == 1100)
        let before = lines(plain), after = lines(Resampler.resample(raw, geometry))
        #expect(before.vertical > 1.2, "\(before)")
        #expect(after.vertical < 0.5, "\(after)")
        #expect(after.horizontal < 0.5 && after.slopes < 0.05, "\(after)")

        // The edges, on the whole frame deskewed.
        let frameBefore = residualBend(Resampler.resample(raw, try plan(raw, try settings(dewarp: false, crop: false),
                                                                         calibration: calibration)), side: .front, stretchMM: 25)
        let frameAfter = residualBend(Resampler.resample(raw, try plan(raw, try settings(dewarp: true, crop: false),
                                                                        calibration: calibration)), side: .front, stretchMM: 25)
        #expect(frameBefore.count == 2 && frameAfter.count == 2)
        #expect(frameBefore.values.min()! > 1.0, "\(frameBefore)")
        #expect(frameAfter.values.max()! < 0.7, "\(frameBefore) -> \(frameAfter)")
    }

    @Test func theDetailsSayWhatTheDewarpDid() throws {
        let processor = PageProcessor(page: try settings(dewarp: true), calibration: .none, orientation: nil)
        let prepared = processor.prepare(fedFrame(shift: drift), side: .front)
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

    /// The tilt of the rows, with the side edges' change of slope taken as
    /// a turn (not the default): a sheet that turns as it is fed, about
    /// the sensor line, comes out with level lines.
    @Test func aTurnFromTheSideEdgesLevelsTheLines() throws {
        // The angle runs from -0.2° to +0.2° along the sheet; the sheet's
        // middle moves sideways by minus its integral.
        let rate = 0.4 * .pi / 180 / 1100
        let raw = fedFrame(shift: { y in -rate * (y - 610) * (y - 610) / 2 }, turn: { y in rate * (y - 610) })
        var geometry = try plan(raw, try settings(dewarp: false))
        let outline = try #require(SheetDetector.detect(raw, side: .front, traceSides: true))
        let before = lines(Resampler.resample(raw, geometry))
        let (rows, result) = Dewarp.plan(outline: outline, ends: nil, frameWidth: raw.width, frameHeight: raw.height,
                                         resolution: 100, feedScale: 1, turnShare: 1)
        #expect(result.outcome == .corrected && abs(result.turn - 0.2) < 0.06, "\(result.detail)")
        geometry.rows = rows
        let after = lines(Resampler.resample(raw, geometry))
        #expect(before.slopes > 0.2, "\(before)")
        #expect(after.slopes < 0.06 && after.vertical < 0.5, "\(after)")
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
    /// does not show it, so nothing moves.
    @Test func aNotchedEdgeMovesNothing() throws {
        let raw = fedFrame(notch: { v in v > 400 && v < 750 ? 2.5 : 0 })
        let geometry = try plan(raw, try settings(dewarp: true))
        let result = try #require(geometry.dewarp)
        #expect(result.outcome != .corrected || result.shift < 0.5, "\(result.detail)")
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

    @Test func oneSideEdgeIsNotEnough() throws {
        // The sheet runs off the frame's right side.
        let raw = fedFrame(width: 870, shift: { y in drift(y) + 30 })
        let outline = try #require(SheetDetector.detect(raw, side: .front, traceSides: true))
        #expect(outline.edges[.left] != nil && outline.edges[.right] == nil)
        let geometry = try plan(raw, try settings(dewarp: true))
        #expect(geometry.dewarp?.outcome == .refused && geometry.rows == nil)
        #expect(geometry.dewarp?.detail.hasPrefix("dewarp: only the left edge was found") == true)
    }

    @Test func tooFewPointsAreRefused() throws {
        var outline = try #require(SheetDetector.detect(fedFrame(shift: drift), side: .front, traceSides: true))
        outline.traces[.right] = Array(outline.traces[.right]!.prefix(30))
        let (rows, result) = Dewarp.plan(outline: outline, ends: nil, frameWidth: 900, frameHeight: 1250, resolution: 100, feedScale: 1)
        #expect(rows == nil && result.outcome == .refused)
        #expect(result.detail == "dewarp: too few points along the right edge (30), so the page is only deskewed")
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
        let raw = fedFrame(shift: drift)
        let geometry = try plan(raw, try settings(dewarp: false))
        #expect(geometry.dewarp == nil && geometry.rows == nil)
        #expect(SheetDetector.detect(raw, side: .front)?.traces.isEmpty == true)
    }
}
