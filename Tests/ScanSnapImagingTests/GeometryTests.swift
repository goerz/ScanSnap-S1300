// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

/// A synthetic frame at 100 dpi: a letter sheet (850 x 1100 px) on the gray
/// backing, turned by `theta`, sheared by the scanner's `shear` (text angle
/// minus side angle), and stretched by `feedScale` along the feed, with a
/// shadow line around it. The sheet carries a dark mark at its top-left
/// corner, so that orientation can be checked.
private func frame(theta: Double, shear: Double = 0, feedScale: Double = 1, crossScale: Double = 1, side: Side = .front,
                   width: Int = 900, height: Int = 1250, leadIn: Double = 60, print: Bool = true) -> RasterPage {
    let sheetW = 850.0, sheetH = 1100.0
    let phi = -shear * .pi / 180
    let map = Matrix2(a: crossScale, b: 0, c: 0, d: feedScale) * Matrix2(a: 1, b: -tan(phi), c: 0, d: 1) * Matrix2.rotation(degrees: theta)
    let inverse = map.inverse
    // The sheet's center in the frame: the back frame starts at the sheet.
    let top = side == .front ? leadIn : 2
    let center = SIMD2(Double(width) / 2, top + sheetH * feedScale / 2)
    var pixels = [UInt8](repeating: 0, count: width * height * 3)
    // Each pixel averages four samples down its height, so that edges
    // carry partial coverage as in a scan, not a hard staircase.
    func sample(_ x: Double, _ y: Double) -> Double {
        let q = inverse * (SIMD2(x, y) - center) + SIMD2(sheetW / 2, sheetH / 2)
        let outside = max(-q.x, q.x - sheetW, -q.y, q.y - sheetH)
        if outside > 2 { return 180 }
        if outside > 0 { return 110 } // shadow
        // A mark near the top-left corner and a band of "text" lines.
        if !print { return 230 }
        if q.x > 60 && q.x < 160 && q.y > 60 && q.y < 100 { return 40 }
        if q.y > 300 && q.y < 800 && q.x > 100 && q.x < 750 && q.y.truncatingRemainder(dividingBy: 30) < 6 { return 50 }
        return 230
    }
    for y in 0..<height {
        for x in 0..<width {
            let sum = (0..<4).reduce(0.0) { $0 + sample(Double(x) + 0.5, Double(y) + (Double($1) + 0.5) / 4) }
            let value = UInt8((sum / 4).rounded())
            let i = (y * width + x) * 3
            pixels[i] = value
            pixels[i + 1] = value
            pixels[i + 2] = value
        }
    }
    return RasterPage(kind: .rgb, width: width, height: height, resolution: 100, pixels: pixels)
}

private func pageSettings(_ changes: (inout Settings.Page) -> Void = { _ in }) throws -> Settings.Page {
    var page = try defaultPage()
    page.rotate = .degrees(0)
    page.rotateBack = .degrees(0)
    changes(&page)
    return page
}

@Suite struct SheetDetection {
    @Test func findsTheEdgesAndTheirAngles() throws {
        let page = frame(theta: 0.8)
        let outline = try #require(SheetDetector.detect(page, side: .front))
        #expect(abs(outline.backing - 180) < 2)
        for edge in SheetOutline.Edge.allCases {
            let angle = try #require(outline.angle(edge), "\(edge)")
            #expect(abs(angle - 0.8) < 0.05, "\(edge): \(angle)")
        }
    }

    @Test func theBackHasNoTopEdge() throws {
        let outline = try #require(SheetDetector.detect(frame(theta: 0, side: .back), side: .back))
        #expect(outline.edges[.top] == nil)
        #expect(outline.edges[.bottom] != nil)
    }

    @Test func aFrameWithoutBackingHasNoOutline() {
        let white = RasterPage(kind: .gray, width: 200, height: 200, resolution: 100, pixels: [UInt8](repeating: 230, count: 200 * 200))
        #expect(SheetDetector.detect(white, side: .front) == nil)
    }

    /// A front frame at 300 dpi: a sheet (rows 150 to 1250, columns 40 to
    /// 960) on the backing (181), with a plain margin of `paper` and inside
    /// it a millimeter grid of 3-pixel lines (40) on paper that reads
    /// `between`. Before the leading edge the sheet casts a dark band of
    /// `band` rows (50).
    private func ruledFrame(paper: Double, between: Double, band: Int, pitch: Double = 300 / 25.4) -> RasterPage {
        let width = 1000, height = 1300
        var pixels = [UInt8](repeating: 181, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                var v = 181.0
                if x >= 40 && x < 960 {
                    if y >= 150 - band && y < 150 { v = 50 }
                    if y >= 150 && y < 1250 {
                        v = paper
                        if x >= 100 && x < 900 && y >= 210 && y < 1190 {
                            let across = (Double(x - 100)).truncatingRemainder(dividingBy: pitch) < 3
                            let along = (Double(y - 210)).truncatingRemainder(dividingBy: pitch) < 3
                            v = across || along ? 40 : between
                        }
                    }
                }
                for k in 0..<3 { pixels[(y * width + x) * 3 + k] = UInt8(v) }
            }
        }
        return RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels)
    }

    /// A ruled grid whose paper between the lines reads near the backing
    /// puts the median inside the sheet at the backing's color; with a dark
    /// band of 8 rows before its leading edge, as the front head casts, the
    /// sheet is still found, all four edges.
    @Test func aDenseGridWithADarkBandBeforeItIsFound() throws {
        let outline = try #require(SheetDetector.detect(ruledFrame(paper: 214, between: 186, band: 8), side: .front))
        #expect(Set(outline.edges.keys) == Set(SheetOutline.Edge.allCases))
        #expect(abs(try #require(outline.edges[.top]).value(at: 500) - 150) < 1.5)
        #expect(abs(try #require(outline.edges[.bottom]).value(at: 500) - 1250) < 1.5)
        #expect(abs(try #require(outline.edges[.left]).value(at: 700) - 40) < 1.5)
        #expect(abs(try #require(outline.edges[.right]).value(at: 700) - 960) < 1.5)
    }

    /// Paper of the backing's color is not told apart: what stands out is
    /// a ruled table on it, which is not the sheet.
    @Test func paperOfTheBackingsColorIsNotFoundByItsPrint() {
        #expect(SheetDetector.detect(ruledFrame(paper: 181, between: 181, band: 0, pitch: 40), side: .front) == nil)
    }

    /// A front frame at 300 dpi, 1000 px wide: a sheet 968 px wide and 1200
    /// rows long on the backing (178, 184, 181), turned by `theta` about
    /// its center at column `centerX`, row 700. Along each side the sheet
    /// casts a shadow 20 counts deep at the edge, which fades out over 12 px
    /// on the left and over 30 px on the right, as measured on a scan.
    private func narrowBackingFrame(theta: Double, centerX: Double) -> RasterPage {
        let width = 1000, height = 1400
        let sheetW = 968.0, sheetH = 1200.0
        let backing = [178.0, 184.0, 181.0], paper = [228.0, 226.0, 222.0]
        let c = cos(theta * .pi / 180), s = sin(theta * .pi / 180)
        var pixels = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                // Four samples across the pixel, so the side edges carry
                // partial coverage.
                var sum = [0.0, 0.0, 0.0]
                for k in 0..<4 {
                    let dx = Double(x) + (Double(k) + 0.5) / 4 - centerX, dy = Double(y) + 0.5 - 700
                    // Into the sheet's frame: the sheet is turned by theta.
                    let u = c * dx + s * dy, v = -s * dx + c * dy
                    let outside = abs(u) - sheetW / 2
                    let fade = u < 0 ? 12.0 : 30.0
                    let drop = abs(v) <= sheetH / 2 && outside > 0 ? max(0, 20 * (1 - outside / fade)) : 0
                    let inside = outside <= 0 && abs(v) <= sheetH / 2
                    for ch in 0..<3 { sum[ch] += inside ? paper[ch] : backing[ch] - drop }
                }
                for ch in 0..<3 { pixels[(y * width + x) * 3 + ch] = UInt8((sum[ch] / 4).rounded()) }
            }
        }
        return RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels)
    }

    /// A slanted sheet close to both sides of the frame: its shadows reach
    /// the left border near its bottom (18 px of backing at the top, 4 at
    /// the bottom) and the right border near its top (14 px, then 28), but
    /// never both on one scan line. Both side edges are found, and with
    /// them the angle, also on the scan lines where the shadow reaches the
    /// border.
    @Test func aSlantedSheetCloseToBothSidesIsFound() throws {
        let theta = atan(14.0 / 1200) * 180 / .pi
        let page = narrowBackingFrame(theta: theta, centerX: 495)
        let found = SheetDetector.detect(page, side: .front)
        let outline = try #require(found)
        let left = try #require(outline.edges[.left]), right = try #require(outline.edges[.right])
        #expect(left.candidates >= 100, "\(left.candidates) points on the left edge")
        #expect(abs(left.value(at: 700) - (495 - 484 * cos(theta * .pi / 180))) < 1.5, "\(left.value(at: 700))")
        #expect(abs(right.value(at: 700) - (495 + 484 * cos(theta * .pi / 180))) < 1.5, "\(right.value(at: 700))")
        for edge in [SheetOutline.Edge.left, .right] {
            let angle = try #require(outline.angle(edge))
            #expect(abs(angle - theta) < 0.05, "\(edge): \(angle)")
        }
    }

    /// Side edges show θ + φ, horizontal lines θ (φ = -shear).
    @Test func shearTiltsOnlyTheSides() throws {
        let outline = try #require(SheetDetector.detect(frame(theta: 0.3, shear: 0.5), side: .front))
        #expect(abs(outline.angle(.left)! - (0.3 - 0.5)) < 0.05)
        #expect(abs(outline.angle(.bottom)! - 0.3) < 0.05)
    }
}

@Suite struct GeometryPlanning {
    @Test func snapsALetterSheetAndUndoesRotationShearAndFeedScale() throws {
        let raw = frame(theta: 0.6, shear: 0.3, feedScale: 1.012)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
                                            settings: try pageSettings(), resolution: 100,
                                            calibration: GeometryCalibration(shearFront: 0.3))
        #expect(geometry.snapped == "letter")
        #expect(geometry.width == 850 && geometry.height == 1100)
        #expect(abs(geometry.angle - 0.6) < 0.05)
        #expect(abs(geometry.feedScale - 1.012) < 0.003)
        // The text band comes out level, and the mark at its place.
        let out = Resampler.resample(raw, geometry)
        #expect(abs(try #require(TextSkew.angle(out))) < 0.05)
        let mark = Luminance(out)[110, 80], paper = Luminance(out)[400, 200]
        #expect(mark < 80 && paper > 200)
    }

    @Test func withoutTheShearConstantTheTextStaysTilted() throws {
        let raw = frame(theta: 0, shear: 0.3)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
                                            settings: try pageSettings(), resolution: 100, calibration: .none)
        let text = try #require(TextSkew.angle(Resampler.resample(raw, geometry)))
        #expect(abs(text - 0.3) < 0.06, "text \(text)")
    }

    @Test func theBackTakesTheFrontsSize() throws {
        let raw = frame(theta: -0.4, feedScale: 1.01, side: .back)
        let outline = try #require(SheetDetector.detect(raw, side: .back))
        let front = SheetSize(width: 850, height: 1100, feedScale: 1.01)
        let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .back,
                                            settings: try pageSettings(), resolution: 100, calibration: .none, front: front)
        #expect(geometry.width == 850 && geometry.height == 1100)
        #expect(geometry.feedScale == 1.01)
        let out = Resampler.resample(raw, geometry)
        #expect(Luminance(out)[110, 80] < 80)
    }

    @Test func anOddSizeKeepsItsMeasuredSize() throws {
        let raw = frame(theta: 0)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
                                            settings: try pageSettings { $0.snap = [] }, resolution: 100, calibration: .none)
        #expect(geometry.snapped == nil)
        #expect(abs(geometry.width - 850) <= 3 && abs(geometry.height - 1100) <= 3)
    }

    @Test func crookedEstimatesAreNotTrusted() throws {
        // A frame wide enough for the turned sheet: one as wide as the
        // frame is a failed detection.
        let raw = frame(theta: 7, width: 1100, height: 1400)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
                                            settings: try pageSettings(), resolution: 100, calibration: .none)
        #expect(geometry.angle == 0)
        #expect(geometry.notes.contains { $0.contains("too large to trust") })
    }

    @Test func quarterTurnsSwapTheSidesAndMoveTheMark() throws {
        let raw = frame(theta: 0)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        func plan(_ rotation: Int) throws -> RasterPage {
            Resampler.resample(raw, GeometryPlanner.plan(
                outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
                settings: try pageSettings(), resolution: 100, calibration: .none, rotation: rotation))
        }
        let quarter = try plan(90)
        #expect(quarter.width == 1100 && quarter.height == 850)
        // Turned clockwise, the top-left mark is at the top right.
        #expect(Luminance(quarter)[1100 - 80, 110] < 80)
        let half = try plan(180)
        #expect(Luminance(half)[850 - 110, 1100 - 80] < 80)
        let three = try plan(270)
        #expect(Luminance(three)[80, 850 - 110] < 80)
    }

    /// A sensor whose pixels are 0.5% wider than nominal makes the sheet
    /// 0.5% narrow; cross_scale undoes it, and the snapped size is the
    /// same either way.
    @Test func crossScaleWidensTheSheetBack() throws {
        let raw = frame(theta: 0.3, crossScale: 0.995)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        func measured(_ calibration: GeometryCalibration) throws -> Double {
            try #require(GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
                                              settings: try pageSettings { $0.snap = [] }, resolution: 100,
                                              calibration: calibration).measured).width
        }
        let plain = try measured(.none), corrected = try measured(GeometryCalibration(crossScale: 0.995))
        // The detector places synthetic edges about a pixel inside, so the
        // ratio is what is checked.
        #expect(abs(corrected / plain - 1 / 0.995) < 0.0005, "\(plain) \(corrected)")
        let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
                                            settings: try pageSettings(), resolution: 100,
                                            calibration: GeometryCalibration(crossScale: 0.995))
        let out = Resampler.resample(raw, geometry)
        // The mark at 60 to 160 px from the left edge, in place.
        #expect(Luminance(out)[62, 80] < 80 && Luminance(out)[158, 80] < 80)
        #expect(Luminance(out)[56, 80] > 200 && Luminance(out)[164, 80] > 200)
    }

    @Test func noCropNoDeskewIsTheFrameItself() throws {
        let raw = frame(theta: 0.5)
        let processor = PageProcessor(page: try pageSettings { $0.crop = false; $0.deskew = .off; $0.blank = .keep },
                                      calibration: .none, orientation: nil)
        let result = processor.process(raw, side: .front)
        #expect(result.unchanged)
        #expect(result.page.pixels == raw.pixels)
    }
}

@Suite struct Calibration {
    @Test func readsTheGeometryFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-geometry-\(UUID().uuidString).toml")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("shear_front_deg = 0.1\nshear_back_deg = -0.07\nnote = \"by hand\"\n".utf8).write(to: url)
        let calibration = try GeometryCalibration.load(url)
        #expect(calibration == GeometryCalibration(shearFront: 0.1, shearBack: -0.07))
        try Data("shear = 1\n".utf8).write(to: url)
        #expect(throws: GeometryCalibration.LoadError.self) { try GeometryCalibration.load(url) }
        #expect(try GeometryCalibration.load(url.appending(path: "missing")) == .none)
    }

    /// The feed's pivot is built in, and the file can override each value.
    @Test func thePivotIsBuiltInAndCanBeOverridden() throws {
        #expect(GeometryCalibration.none.pivot == FeedPivot(distanceMM: 9.8, headDistanceMM: 12.8, offsetMM: 11))
        #expect(abs(FeedPivot.s1300.distance(.front) - 22.6) < 1e-9 && FeedPivot.s1300.distance(.back) == 9.8)
        // The back head's frame is mirrored.
        let column = (FeedPivot.s1300.column(.front, frameWidth: 2592, resolution: 300),
                      FeedPivot.s1300.column(.back, frameWidth: 2592, resolution: 300))
        #expect(abs(column.0 - 1425.9) < 0.1 && abs(column.0 + column.1 - 2592) < 1e-9)
        let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-geometry-\(UUID().uuidString).toml")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("pivot_distance_mm = 8\npivot_offset_mm = -2.5\n".utf8).write(to: url)
        #expect(try GeometryCalibration.load(url).pivot == FeedPivot(distanceMM: 8, headDistanceMM: 12.8, offsetMM: -2.5))
        try Data("head_distance_mm = 60\n".utf8).write(to: url)
        #expect(throws: GeometryCalibration.LoadError.self) { try GeometryCalibration.load(url) }
    }
}

@Suite struct BlankPages {
    @Test func inkFractionSeparatesBlankFromText() throws {
        let raw = frame(theta: 0)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let page = Resampler.resample(raw, GeometryPlanner.plan(
            outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
            settings: try pageSettings(), resolution: 100, calibration: .none))
        #expect(BlankDetector.inkFraction(page) > 0.05)
        var plain = [UInt8](repeating: 228, count: 850 * 1100)
        // A few specks and a faint shade: still blank.
        for i in stride(from: 5000, to: plain.count, by: 97_001) { plain[i] = 0 }
        for i in 300_000..<340_000 { plain[i] = 200 }
        let blank = RasterPage(kind: .gray, width: 850, height: 1100, resolution: 100, pixels: plain)
        #expect(BlankDetector.inkFraction(blank) < 0.0001)
    }
}

/// The text angle is the instrument of the deskew check, so it is checked
/// itself, on known angles near and away from 0.
@Suite struct TextSkewAccuracy {
    @Test(arguments: [-0.7, -0.1, 0.0, 0.05, 0.1, 0.3, 0.6, 1.0])
    func measures(_ theta: Double) throws {
        let t = try #require(TextSkew.angle(frame(theta: theta)))
        // At 100 dpi the text band is 650 px wide, so 0.05° moves its ends
        // by half a pixel; 0.04° is about what the page resolves.
        #expect(abs(t - theta) < 0.04, "theta \(theta) measured \(t)")
    }
}

@Suite struct BlankDecisions {
    private func pages(_ blanks: [(Bool, Bool)]) -> [BlankDecision.Page] {
        blanks.enumerated().flatMap { index, pair in
            [BlankDecision.Page(sheet: index + 1, side: .front, blank: pair.0),
             BlankDecision.Page(sheet: index + 1, side: .back, blank: pair.1)]
        }
    }

    @Test func singleSidedLosesItsBacks() {
        let (drop, report) = BlankDecision.decide(pages([(false, true), (true, true), (false, true)]), mode: .auto, sides: .duplex)
        #expect(drop == [1, 3, 5])
        #expect(report == "single-sided: dropped 3 blank backs")
    }

    @Test func oneBackWithContentKeepsEveryPageButABlankLastOne() {
        let (drop, report) = BlankDecision.decide(pages([(false, true), (false, false), (true, true)]), mode: .auto, sides: .duplex)
        #expect(drop == [5])
        #expect(report == "double-sided (back of sheet 2 has content): kept 2 blank pages, dropped the blank last page")
        let (none, kept) = BlankDecision.decide(pages([(false, true), (false, false), (false, false)]), mode: .auto, sides: .duplex)
        #expect(none.isEmpty)
        #expect(kept == "double-sided (back of sheet 2 has content): kept 1 blank page")
    }

    @Test func aStackLoadedTheOtherWayUpLosesItsFronts() {
        let (drop, _) = BlankDecision.decide(pages([(true, false), (true, true)]), mode: .auto, sides: .duplex)
        #expect(drop == [0, 2])
    }

    @Test func dropAndKeepAndOneSide() {
        let all = pages([(false, true), (false, false), (true, false)])
        #expect(BlankDecision.decide(all, mode: .drop, sides: .duplex).drop == [1, 4])
        #expect(BlankDecision.decide(all, mode: .keep, sides: .duplex).drop.isEmpty)
        let fronts = [BlankDecision.Page(sheet: 1, side: .front, blank: true)]
        #expect(BlankDecision.decide(fronts, mode: .auto, sides: .front).drop.isEmpty)
    }
}

@Suite struct MixedSizes {
    private let snap = ["letter", "legal", "a5"].map { PaperSize.named($0)! }

    @Test func twoLettersOverlappingAreFlaggedOnlyBeyondTheLongestSizeOfTheirWidth() {
        let tolerance = Length(millimeters: 10), snapTolerance = Length(millimeters: 4)
        #expect(PageProcessor.multifeed(width: 216, length: 380, snap: snap, snapTolerance: snapTolerance, tolerance: tolerance) != nil)
        // Up to legal plus the tolerance, a letter-wide sheet is fine.
        #expect(PageProcessor.multifeed(width: 216, length: 360, snap: snap, snapTolerance: snapTolerance, tolerance: tolerance) == nil)
        // Other widths are never flagged: a receipt, a check.
        #expect(PageProcessor.multifeed(width: 80, length: 500, snap: snap, snapTolerance: snapTolerance, tolerance: tolerance) == nil)
        // An A5 sheet fed sideways is 210 mm wide, longer than 158 mm is suspect.
        let sideways = PageProcessor.multifeed(width: 210, length: 175, snap: snap, snapTolerance: snapTolerance, tolerance: tolerance)
        #expect(sideways?.contains("a5 sideways") == true)
    }

    @Test func aSheetFedSidewaysSnapsToItsSize() throws {
        // A 2.75 x 6 in check fed sideways: 2.75 in along the feed.
        let page = try pageSettings { $0.snap = [PaperSize(custom: "2.75in x 6in")!] }
        let width = 600.0, length = 275.0 * 1.008
        var pixels = [UInt8](repeating: 180, count: 700 * 400)
        for y in 40..<(40 + Int(length)) { for x in 50..<(50 + Int(width)) { pixels[y * 700 + x] = 230 } }
        let raw = RasterPage(kind: .gray, width: 700, height: 400, resolution: 100, pixels: pixels)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
                                            settings: page, resolution: 100, calibration: .none)
        #expect(geometry.snapped?.hasSuffix(" sideways") == true, "\(geometry.snapped ?? "nil")")
        #expect(geometry.width == 600 && geometry.height == 275)
        #expect(abs(geometry.feedScale - 1.008) < 0.005)
    }
}

/// A front frame at 300 dpi with the leading band: the paper below the top
/// edge darkened by up to `depth` (fraction), more in the middle than at
/// the sides, over the first 130 rows.
private func bandFrame(paper: (UInt8, UInt8, UInt8), depth: Double, pattern: Bool = false,
                       bar: (rows: Range<Int>, columns: ClosedRange<Double>)? = nil) -> RasterPage {
    let width = 1200, height = 1000, top = 100, left = 50, right = 1150
    var pixels = [UInt8](repeating: 0, count: width * height * 3)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 3
            guard y >= top, x >= left, x < right else {
                pixels[i] = 178; pixels[i + 1] = 184; pixels[i + 2] = 181
                continue
            }
            var c = [Double(paper.0), Double(paper.1), Double(paper.2)]
            if pattern {
                // A picture to the edge: no paper anywhere.
                let v = 205 + 45 * sin(Double(x) / 9) * cos(Double(y) / 13)
                c = [v, v, 0.95 * v]
            }
            if let bar, bar.rows.contains(y - top), bar.columns.contains(Double(x - left) / Double(right - left)) {
                // A light gray printed bar.
                c = c.map { $0 * 0.9 }
            }
            let k = Double(y - top)
            if k < 130 {
                let across = 0.4 + 0.6 * sin(.pi * Double(x - left) / Double(right - left))
                // A sharp part that eases into a plateau over rows 20 to 35,
                // as on the scanner.
                let stage = k < 20 ? 1 : (k < 35 ? 1 - 0.5 * (k - 20) / 15 : 0.5)
                let factor = 1 - depth * across * stage * (k < 100 ? 1 : (130 - k) / 30)
                c = c.map { $0 * factor }
            }
            pixels[i] = UInt8(c[0].rounded()); pixels[i + 1] = UInt8(c[1].rounded()); pixels[i + 2] = UInt8(c[2].rounded())
        }
    }
    return RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels)
}

@Suite struct LeadingBandCorrection {
    private func levels(_ page: RasterPage, row: Int, x: Int) -> (Double, Double, Double) {
        let i = (row * page.width + x) * 3
        return (Double(page.pixels[i]), Double(page.pixels[i + 1]), Double(page.pixels[i + 2]))
    }

    @Test func whitePaperComesBackLevel() throws {
        let raw = bandFrame(paper: (232, 233, 231), depth: 0.1)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let (out, result) = EdgeBand.correct(raw, outline: outline)
        #expect(result.method == .relative && result.coverage > 0.9)
        for row in [101, 105, 120, 150, 190, 220] {
            for x in [100, 400, 600, 900, 1100] {
                let c = levels(out, row: row, x: x)
                #expect(abs(c.0 - 232) <= 3 && abs(c.2 - 231) <= 3, "row \(row) x \(x): \(c)")
            }
        }
        // Below the band nothing changes.
        #expect(levels(out, row: 400, x: 600) == levels(raw, row: 400, x: 600))
    }

    @Test func tintedPaperKeepsItsColor() throws {
        let raw = bandFrame(paper: (200, 225, 240), depth: 0.1)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let (out, result) = EdgeBand.correct(raw, outline: outline)
        #expect(result.method == .relative)
        let c = levels(out, row: 110, x: 600)
        #expect(abs(c.0 - 200) <= 3 && abs(c.1 - 225) <= 3 && abs(c.2 - 240) <= 3, "\(c)")
    }

    @Test func aPictureToTheEdgeIsLeftAlone() throws {
        let raw = bandFrame(paper: (0, 0, 0), depth: 0.1, pattern: true)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let (out, result) = EdgeBand.correct(raw, outline: outline)
        #expect(result.method == .none)
        #expect(out.pixels == raw.pixels)
    }

    /// The guard: a light printed bar at the top is not the band.
    @Test func aFullWidthBarIsLeftAlone() throws {
        let raw = bandFrame(paper: (232, 233, 231), depth: 0.06, bar: (20..<110, 0...1))
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let (out, result) = EdgeBand.correct(raw, outline: outline)
        #expect(result.guarded > 0)
        for x in [100, 400, 600, 900, 1100] {
            for row in [130, 160, 190] {
                #expect(abs(levels(out, row: row, x: x).0 - levels(raw, row: row, x: x).0) <= 3, "row \(row) x \(x)")
            }
        }
    }

    @Test func aBarInTheMiddleThirdIsKeptAndTheSidesCorrected() throws {
        let raw = bandFrame(paper: (232, 233, 231), depth: 0.06, bar: (20..<110, 0.34...0.66))
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let (out, result) = EdgeBand.correct(raw, outline: outline)
        #expect(result.guarded > 0)
        // The bar keeps its level against the paper below it.
        let bar = levels(out, row: 160, x: 600).0, below = levels(out, row: 400, x: 600).0
        #expect(abs(bar / below - 0.9) < 3 / 232, "bar \(bar), paper below \(below)")
        // The outer thirds come back to the paper level.
        for x in [150, 1050] { #expect(abs(levels(out, row: 160, x: x).0 - 232) <= 3, "x \(x)") }
    }

    @Test func aBarDownPastTheReferenceNeedsNothing() throws {
        let raw = bandFrame(paper: (232, 233, 231), depth: 0, bar: (0..<600, 0...1))
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let (out, _) = EdgeBand.correct(raw, outline: outline)
        for x in [100, 600, 1100] {
            for row in [101, 150, 250] {
                #expect(abs(levels(out, row: row, x: x).0 - levels(raw, row: row, x: x).0) <= 2, "row \(row) x \(x)")
            }
        }
    }
}

/// A back frame at 300 dpi with the back head's light band at the trailing
/// (bottom) edge: `excess` brighter over the last 120 rows, dropping to
/// 0.4 of that by row 140, and a tail fading out by row 450. Paper fills
/// rows 50 to 1350 and columns 50 to 1150; the rest is backing.
private func trailingFrame(paper: (UInt8, UInt8, UInt8), excess: Double, pattern: Bool = false,
                           bar: Range<Int>? = nil) -> RasterPage {
    let width = 1200, height = 1450, top = 50, bottom = 1350, left = 50, right = 1150
    var pixels = [UInt8](repeating: 0, count: width * height * 3)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 3
            guard y >= top, y < bottom, x >= left, x < right else {
                pixels[i] = 150; pixels[i + 1] = 154; pixels[i + 2] = 151
                continue
            }
            var c = [Double(paper.0), Double(paper.1), Double(paper.2)]
            if pattern {
                let v = 205 + 45 * sin(Double(x) / 9) * cos(Double(y) / 13)
                c = [v, v, 0.95 * v]
            }
            let k = Double(bottom - 1 - y)
            if let bar, bar.contains(Int(k)) { c = c.map { $0 * 0.9 } }
            let across = 0.5 + 0.5 * sin(.pi * Double(x - left) / Double(right - left))
            let stage = k < 120 ? 1 : (k < 140 ? 1 - 0.6 * (k - 120) / 20 : (k < 450 ? 0.4 * (450 - k) / 310 : 0))
            c = c.map { min(255, $0 * (1 + excess * across * stage)) }
            pixels[i] = UInt8(c[0].rounded()); pixels[i + 1] = UInt8(c[1].rounded()); pixels[i + 2] = UInt8(c[2].rounded())
        }
    }
    return RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels)
}

@Suite struct TrailingBandCorrection {
    private func level(_ page: RasterPage, row: Int, x: Int) -> Double { Double(page.pixels[(row * page.width + x) * 3]) }

    @Test func whitePaperComesBackLevel() throws {
        let raw = trailingFrame(paper: (220, 221, 219), excess: 0.1)
        let outline = try #require(SheetDetector.detect(raw, side: .back))
        let (out, result) = EdgeBand.correct(raw, outline: outline, end: .trailing)
        #expect(result.method == .relative && result.coverage > 0.9)
        #expect(result.maxGain < 0.95)
        for k in [1, 5, 60, 130, 200, 350, 500] {
            for x in [100, 400, 600, 900, 1100] {
                #expect(abs(level(out, row: 1349 - k, x: x) - 220) <= 3, "row \(k) from the bottom, x \(x)")
            }
        }
        // Past the band nothing changes.
        #expect(level(out, row: 600, x: 600) == level(raw, row: 600, x: 600))
    }

    @Test func aPrintedBarAtTheBottomIsKept() throws {
        let raw = trailingFrame(paper: (220, 221, 219), excess: 0.06, bar: 20..<110)
        let outline = try #require(SheetDetector.detect(raw, side: .back))
        let (out, result) = EdgeBand.correct(raw, outline: outline, end: .trailing)
        #expect(result.guarded > 0)
        // Never darker than as scanned: the bar is not taken for band.
        for x in [100, 600, 1100] {
            #expect(level(out, row: 1349 - 60, x: x) >= level(raw, row: 1349 - 60, x: x) - 3, "x \(x)")
        }
    }

    @Test func aPictureToTheEdgeIsLeftAlone() throws {
        let raw = trailingFrame(paper: (0, 0, 0), excess: 0.1, pattern: true)
        let outline = try #require(SheetDetector.detect(raw, side: .back))
        let (out, result) = EdgeBand.correct(raw, outline: outline, end: .trailing)
        #expect(result.method == .none)
        #expect(out.pixels == raw.pixels)
    }
}

/// The middle of a frame, without any of the sheet's edges.
private func interior(_ page: RasterPage, x0: Int = 150, y0: Int = 250, x1: Int = 750, y1: Int = 950) -> RasterPage {
    var pixels: [UInt8] = []
    for y in y0..<y1 { pixels += page.pixels[(y * page.width + x0) * 3..<(y * page.width + x1) * 3] }
    return RasterPage(kind: .rgb, width: x1 - x0, height: y1 - y0, resolution: page.resolution, pixels: pixels)
}

@Suite struct TextDeskew {
    @Test func textLinesHaveAClearPeakAndNoiseHasNot() throws {
        let lines = try #require(TextSkew.measure(interior(frame(theta: 0.6))))
        #expect(abs(lines.angle - 0.6) < 0.05)
        #expect(lines.sharpness >= TextSkew.clearPeak)
        var state: UInt64 = 3
        let noise = RasterPage(kind: .gray, width: 600, height: 600, resolution: 100, pixels: (0..<360_000).map { _ in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 60 == 0 ? 40 : 230
        })
        if let flat = TextSkew.measure(noise) { #expect(flat.sharpness < TextSkew.clearPeak) }
    }

    @Test func aQuarterTurnMovesThePixels() {
        let page = RasterPage(kind: .gray, width: 3, height: 2, resolution: 100, pixels: [1, 2, 3, 4, 5, 6])
        #expect(page.quarterTurned(90).pixels == [4, 1, 5, 2, 6, 3] && page.quarterTurned(90).width == 2)
        #expect(page.quarterTurned(180).pixels == [6, 5, 4, 3, 2, 1])
        #expect(page.quarterTurned(270).pixels == [3, 6, 2, 5, 1, 4])
    }

    @Test func withoutEdgesTheTextLinesStraightenThePage() throws {
        let raw = interior(frame(theta: 0.6))
        let processor = PageProcessor(page: try pageSettings(), calibration: GeometryCalibration(), orientation: nil)
        let prepared = processor.prepare(raw, side: .front)
        #expect(abs(prepared.geometry.angle - 0.6) < 0.05)
        #expect(prepared.geometry.angleSource == "text lines (no sheet edge found)")
        // With "edges", it stays as it is.
        let edges = PageProcessor(page: try pageSettings { $0.deskew = .edges }, calibration: GeometryCalibration(), orientation: nil)
        #expect(edges.prepare(raw, side: .front).geometry.angle == 0)
    }

    @Test func aSideWithoutInkTakesTheEdgesUnderText() throws {
        let processor = PageProcessor(page: try pageSettings { $0.deskew = .text }, calibration: GeometryCalibration(), orientation: nil)
        let sheet = processor.prepareSheet(front: frame(theta: 0.6), back: frame(theta: -0.6, side: .back, print: false))
        let front = try #require(sheet.front), back = try #require(sheet.back)
        #expect(front.geometry.angleSource == "text lines")
        #expect(back.geometry.angleSource == "side edges" && abs(back.geometry.angle + 0.6) < 0.1)
        #expect(back.details.contains("no ink on this side, so its edges straighten it, not the text lines"))
        #expect(!back.notes.contains { $0.hasPrefix("no clear text lines") })
    }

    @Test func textModePrefersTheTextLines() throws {
        let raw = frame(theta: 0.6, shear: 0.3)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: .front,
                                            settings: try pageSettings { $0.deskew = .text }, resolution: 100,
                                            calibration: GeometryCalibration(), textAngle: 0.6)
        // Without the shear constant the side edges would give 0.3; the text gives 0.6.
        #expect(abs(geometry.angle - 0.6) < 1e-9 && geometry.angleSource == "text lines")
    }
}
