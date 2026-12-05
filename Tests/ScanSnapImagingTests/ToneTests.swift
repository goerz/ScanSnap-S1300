// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

/// A 300 dpi page, 1200 x 1500: paper of color `paper` that darkens by 8
/// percent from left to right (the sensor's unevenness), with lines of
/// "text", a black box, and a light shaded box.
private func page(paper: (Double, Double, Double), picture: Bool = false) -> RasterPage {
    let width = 1200, height = 1500
    var pixels = [UInt8](repeating: 0, count: width * height * 3)
    for y in 0..<height {
        for x in 0..<width {
            let shade = 1 - 0.08 * Double(x) / Double(width)
            var c = [paper.0 * shade, paper.1 * shade, paper.2 * shade]
            if picture {
                let v = 120 + 100 * sin(Double(x) / 23) * cos(Double(y) / 31)
                c = [v, 0.7 * v, 255 - v]
            } else if y > 200 && y < 600 && x > 100 && x < 1100 && y % 40 < 8 && (x / 30) % 4 != 3 {
                c = [30, 30, 30]  // text
            } else if y > 700 && y < 1000 && x > 100 && x < 500 {
                c = [20, 20, 20]  // a black box
            } else if y > 700 && y < 1000 && x > 600 && x < 1100 {
                c = c.map { $0 * 0.85 }  // a light shaded box
            }
            let i = (y * width + x) * 3
            for k in 0..<3 { pixels[i + k] = UInt8(min(255, max(0, c[k].rounded()))) }
        }
    }
    return RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels)
}

private func pixel(_ page: RasterPage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
    let i = (y * page.width + x) * 3
    return (Int(page.pixels[i]), Int(page.pixels[i + 1]), Int(page.pixels[i + 2]))
}

@Suite struct BackgroundNormalization {
    @Test func whitePaperIsFlattenedAndDarkAreasSurvive() {
        let raw = page(paper: (232, 233, 232))
        let (out, result) = Background.process(raw, setting: .auto)
        #expect(result.decision == .white)
        // Paper is white across the whole width.
        for x in [20, 600, 1180] {
            let c = pixel(out, x, 100)
            #expect(c.0 >= 252 && c.1 >= 252 && c.2 >= 252, "x \(x): \(c)")
        }
        // Text and the black box stay dark; the shaded box keeps its shade.
        #expect(pixel(out, 500, 203).0 < 60)
        #expect(pixel(out, 300, 850).0 < 40)
        let shaded = pixel(out, 850, 850).0
        #expect(shaded > 200 && shaded < 230, "shaded box \(shaded)")
    }

    @Test func tintedPaperAndPicturesKeepTheirTones() {
        let tinted = page(paper: (200, 225, 240))
        let (out, result) = Background.process(tinted, setting: .auto)
        #expect(result.decision == .keep)
        #expect(result.reason.hasPrefix("tinted"))
        #expect(out.pixels == tinted.pixels)
        let picture = page(paper: (0, 0, 0), picture: true)
        let (_, pictureResult) = Background.process(picture, setting: .auto)
        #expect(pictureResult.decision == .keep)
    }

    @Test func theSettingOverridesTheDecision() {
        let tinted = page(paper: (200, 225, 240))
        #expect(Background.process(tinted, setting: .white).result.decision == .white)
        #expect(Background.process(tinted, setting: .keep, force: true).result.decision == .white)
        let white = page(paper: (232, 233, 232))
        #expect(Background.process(white, setting: .keep).result.decision == .keep)
    }
}

/// A 300 dpi gray sheet side, 1200 x 1500, white paper. `glyphs` are
/// blocks of 20 x 30 px at level `level`, in lines every 60 rows.
private func side(lines: ClosedRange<Int>? = nil, level: UInt8 = 20, mirrored: Bool = false,
                  footer: Bool = false, on base: RasterPage? = nil) -> RasterPage {
    let width = 1200, height = 1500
    var pixels = base?.pixels ?? [UInt8](repeating: 255, count: width * height)
    func block(_ x0: Int, _ y0: Int, _ w: Int, _ h: Int) {
        for y in y0..<(y0 + h) {
            for x in x0..<(x0 + w) {
                let sx = mirrored ? width - 1 - x : x
                pixels[y * width + sx] = min(pixels[y * width + sx], level)
            }
        }
    }
    if let lines {
        for line in lines {
            for g in 0..<20 where (g * 7 + line) % 5 != 0 {
                block(150 + 40 * g, 300 + 60 * line, 20, 30)
            }
        }
    }
    if footer {
        for g in 0..<10 { block(300 + 35 * g, 1300, 20, 30) }
    }
    return RasterPage(kind: .gray, width: width, height: height, resolution: 300, pixels: pixels)
}

@Suite struct ShowThroughAndBlankBacks {
    /// The front: ten lines of near-black print.
    let front = side(lines: 0...9)

    @Test func darkShowThroughIsNotInk() {
        // The front's print seen through the paper, mirrored, at half its
        // darkness: dark enough to pass for ink on its own.
        let back = side(lines: 0...9, level: 137, mirrored: true)
        #expect(BlankDetector.measure(back).fraction > 0.01)
        let m = BlankDetector.measure(back, other: front)
        #expect(m.marks == 0)
        #expect(m.showThrough > 100)
        #expect(m.fraction < 0.0001)
    }

    @Test func aFooterLineMakesTheBackNotBlank() {
        let back = side(footer: true, on: side(lines: 0...9, level: 137, mirrored: true))
        let m = BlankDetector.measure(back, other: front)
        #expect(m.marks == 10)
        #expect(m.fraction > 0.0001)
    }

    @Test func printOverTheFrontsPrintIsCounted() {
        // Text on the back where the front has text too: as dark as the
        // front's, so it is print, not show-through.
        let back = side(lines: 0...9, mirrored: true)
        let m = BlankDetector.measure(back, other: front)
        #expect(m.showThrough == 0)
        #expect(m.marks > 100)
    }

    @Test func droppedPagesWithFaintMarksAreNamed() {
        let pages = [
            BlankDecision.Page(sheet: 1, side: .front, blank: false),
            BlankDecision.Page(sheet: 1, side: .back, blank: true, faint: 0.0021),
            BlankDecision.Page(sheet: 2, side: .front, blank: false),
            BlankDecision.Page(sheet: 2, side: .back, blank: true),
        ]
        let (drop, report) = BlankDecision.decide(pages, mode: .auto, sides: .duplex)
        #expect(drop == [1, 3])
        #expect(report == "single-sided: dropped 2 blank backs")
        #expect(BlankDecision.faintDrops(pages, drop: drop)
            == ["dropped the back of sheet 1 as blank, but it holds faint marks (0.0021 of the page)"])
    }
}

/// A blank 300 dpi back, 1200 x 1500, flattened (paper at 255), with holes
/// that show the back head's backing (0.65 of paper) inside a shadow rim.
private func punched(holes: [(x: Int, y: Int, radius: Double)], rim: Double, crescent: Bool = false,
                     footerAt: Int? = nil) -> RasterPage {
    let width = 1200, height = 1500
    var pixels = [UInt8](repeating: 255, count: width * height)
    for hole in holes {
        // The interior at the backing level with a little noise, a shadow
        // rim (all round, or on the side away from the light), and a soft
        // edge to the paper that passes through the backing level.
        let reach = Int(hole.radius + rim) + 3
        for y in (hole.y - reach)...(hole.y + reach) {
            for x in (hole.x - reach)...(hole.x + reach) {
                let d = (Double(x - hole.x) * Double(x - hole.x) + Double(y - hole.y) * Double(y - hole.y)).squareRoot()
                let shaded = !crescent || y > hole.y
                let i = y * width + x
                if d <= hole.radius { pixels[i] = UInt8(164 + (x * 7 + y * 13) % 5) }
                else if d <= hole.radius + rim && shaded { pixels[i] = 100 }
                else if d <= hole.radius + rim + 1 { pixels[i] = 170 }
                else if d <= hole.radius + rim + 2 { pixels[i] = 215 }
            }
        }
    }
    if let footerAt {
        for g in 0..<10 {
            for y in 300..<330 {
                for x in (footerAt + 35 * g)..<(footerAt + 35 * g + 20) { pixels[y * width + x] = 20 }
            }
        }
    }
    return RasterPage(kind: .gray, width: width, height: height, resolution: 300, pixels: pixels)
}

@Suite struct HolesInBlankPages {
    /// Three 7 mm punch holes, centered 0.5 in from the left edge.
    let punchHoles = [(x: 150, y: 300, radius: 41.0), (x: 150, y: 750, radius: 41.0), (x: 150, y: 1200, radius: 41.0)]

    @Test func punchHolesLeaveTheBackBlank() {
        let page = punched(holes: punchHoles, rim: 5)
        // Without the backing level the rims are 2500 px of ink.
        #expect(BlankDetector.measure(page).fraction > 0.0001)
        let m = BlankDetector.measure(page, backing: 0.65)
        #expect(m.holes == 3)
        #expect(m.marks == 0)
        #expect(m.faint < InkMeasure.faintFloor)
    }

    @Test func holesWithAShadowOnOneSideLeaveTheBackBlank() {
        let m = BlankDetector.measure(punched(holes: punchHoles, rim: 6, crescent: true), backing: 0.65)
        #expect(m.holes == 3)
        #expect(m.marks == 0)
    }

    @Test func stapleHolesLeaveTheBackBlank() {
        let page = punched(holes: [(x: 400, y: 200, radius: 5), (x: 560, y: 200, radius: 5)], rim: 3)
        #expect(BlankDetector.measure(page).marks == 2)
        let m = BlankDetector.measure(page, backing: 0.65)
        #expect(m.holes == 2)
        #expect(m.marks == 0)
    }

    @Test func printNextToAHoleStillCounts() {
        // A line of print starting 4 px from the rim of the top hole.
        let page = punched(holes: punchHoles, rim: 5, footerAt: 200)
        let m = BlankDetector.measure(page, backing: 0.65)
        #expect(m.marks == 10)
        #expect(m.fraction > 0.0001)
    }

    @Test func aGrayBoxAtTheBackingLevelIsNotAHole() {
        // A 40 x 25 mm gray box with a word in it.
        var pixels = [UInt8](repeating: 255, count: 1200 * 1500)
        for y in 400..<700 { for x in 300..<770 { pixels[y * 1200 + x] = 166 } }
        for g in 0..<8 { for y in 530..<560 { for x in (360 + 45 * g)..<(380 + 45 * g) { pixels[y * 1200 + x] = 20 } } }
        let page = RasterPage(kind: .gray, width: 1200, height: 1500, resolution: 300, pixels: pixels)
        let m = BlankDetector.measure(page, backing: 0.65)
        #expect(m.holes == 0)
        #expect(m.marks == 8)
    }
}

extension HolesInBlankPages {
    @Test func aCreaseIsNotAHole() {
        // A fold's crease across the page at the backing level, broken into
        // patches, with a line of print 4 px above it.
        var pixels = [UInt8](repeating: 255, count: 1200 * 1500)
        for x in 100..<1100 where (x / 30) % 3 != 2 {
            for y in 700..<712 { pixels[y * 1200 + x] = 166 }
        }
        for g in 0..<10 { for y in 666..<696 { for x in (300 + 35 * g)..<(320 + 35 * g) { pixels[y * 1200 + x] = 20 } } }
        let page = RasterPage(kind: .gray, width: 1200, height: 1500, resolution: 300, pixels: pixels)
        let m = BlankDetector.measure(page, backing: 0.65)
        #expect(m.holes == 0)
        #expect(m.marks == 10)
        #expect(m.fraction == BlankDetector.measure(page).fraction)
    }
}

/// A flattened 300 dpi color page, 1200 x 1500, white, with five lines of
/// black text in the middle; `draw` adds to it.
private func colorPage(fringes: Bool = false, _ draw: (inout [UInt8], Int) -> Void = { _, _ in }) -> RasterPage {
    let width = 1200, height = 1500
    var pixels = [UInt8](repeating: 255, count: width * height * 3)
    for line in 0..<5 {
        for g in 0..<20 where (g + line) % 6 != 0 {
            for y in (400 + 60 * line)..<(430 + 60 * line) {
                for x in (250 + 35 * g)..<(250 + 35 * g + 20) {
                    let i = (y * width + x) * 3
                    pixels[i] = 25; pixels[i + 1] = 25; pixels[i + 2] = 25
                }
            }
        }
    }
    if fringes {
        // The LEDs' misregistration: red half a row later, blue half a row
        // earlier than green, along the feed (a chroma of 115 at the
        // edges; the scanner's black text reaches 135).
        let source = pixels
        for y in 1..<(height - 1) {
            for x in 0..<width {
                let i = (y * width + x) * 3, above = ((y - 1) * width + x) * 3, below = ((y + 1) * width + x) * 3
                pixels[i] = UInt8((Int(source[i]) + Int(source[above])) / 2)
                pixels[i + 2] = UInt8((Int(source[i + 2]) + Int(source[below + 2])) / 2)
            }
        }
    }
    draw(&pixels, width)
    return RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels)
}

@Suite struct ColorModeDetection {
    @Test func blackTextIsMono() {
        #expect(ColorMode.decide(colorPage(), background: nil).mode == .mono)
        #expect(ColorMode.decide(colorPage(fringes: true), background: nil).mode == .mono)
    }

    @Test func aBlueSignatureIsColor() {
        // A ballpoint stroke 3 px wide, 70 mm long.
        let page = colorPage { pixels, width in
            for x in 300..<1100 {
                let yc = 900 + Int(25 * sin(Double(x) / 17))
                for y in yc..<(yc + 3) {
                    let i = (y * width + x) * 3
                    pixels[i] = 40; pixels[i + 1] = 55; pixels[i + 2] = 150
                }
            }
        }
        let decision = ColorMode.decide(page, background: nil)
        #expect(decision.mode == .color, "\(decision.reason)")
    }

    @Test func colorNearTheEdgeDoesNotCount() {
        // A red mark 10 mm in from the edge (edge shadows and torn tape).
        let page = colorPage { pixels, width in
            for y in 600..<700 { for x in 110..<170 { pixels[(y * width + x) * 3 + 1] = 40; pixels[(y * width + x) * 3 + 2] = 40 } }
        }
        #expect(ColorMode.decide(page, background: nil).mode == .mono)
    }

    @Test func aShadedBoxOrAPictureIsGray() {
        let shaded = colorPage { pixels, width in
            for y in 1000..<1350 { for x in 250..<950 { for k in 0..<3 { pixels[(y * width + x) * 3 + k] = 217 } } }
        }
        #expect(ColorMode.decide(shaded, background: nil).mode == .gray)
        let picture = colorPage { pixels, width in
            for y in 1000..<1350 {
                for x in 250..<950 {
                    let v = UInt8(120 + 60 * sin(Double(x) / 40) * cos(Double(y) / 50))
                    for k in 0..<3 { pixels[(y * width + x) * 3 + k] = v }
                }
            }
        }
        #expect(ColorMode.decide(picture, background: nil).mode == .gray)
    }

    @Test func tintedPaperIsColor() {
        let tinted = Background.Result(decision: .keep, reason: "tinted paper", paper: (200, 225, 240), coverage: 0.9,
                                       tinted: true)
        #expect(ColorMode.decide(colorPage(), background: tinted).mode == .color)
    }
}

@Suite struct Binarization {
    @Test func sauvolaFollowsUnevenPaperAndKeepsPenStrokes() {
        // Paper from 150 to 250 across the page, text at 0.3 of the paper,
        // and a pen stroke at 140 on the light side.
        let width = 1000, height = 400
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let paper = 150 + 100 * Double(x) / Double(width)
                var v = paper
                if y >= 100 && y < 130 && (x / 25) % 2 == 0 { v = 0.3 * paper }
                if y >= 250 && y < 253 && x > 700 { v = 140 }
                pixels[y * width + x] = UInt8(v.rounded())
            }
        }
        let page = RasterPage(kind: .gray, width: width, height: height, resolution: 300, pixels: pixels)
        let mono = page.binarized(.adaptive, threshold: 165)
        func white(_ x: Int, _ y: Int) -> Bool { mono.pixels[y * RasterPage.bytesPerRow(.mono, width) + x / 8] & (0x80 >> UInt8(x % 8)) != 0 }
        for x in [10, 500, 990] { #expect(white(x, 50) && white(x, 350), "paper at x \(x)") }
        for x in [10, 510, 960] { #expect(!white(x, 115), "text at x \(x)") }
        #expect(!white(850, 251))
        // A fixed threshold loses the dark side's paper.
        let fixed = page.binarized(.fixed, threshold: 165)
        #expect(fixed.pixels[50 * RasterPage.bytesPerRow(.mono, width)] & 0x80 == 0)
    }
}

/// Print, and a pencil stroke at 0.75 of the paper, 3 px wide and 60 mm
/// long.
private func pencilNote() -> RasterPage {
    var pixels = side(lines: 0...9).pixels
    for y in 1150..<1153 {
        for x in 200..<909 { pixels[y * 1200 + x] = 191 }
    }
    return RasterPage(kind: .gray, width: 1200, height: 1500, resolution: 300, pixels: pixels)
}

@Suite struct FaintMarks {
    /// Automatic mode on a gray side; no geometry steps.
    private func processor() throws -> PageProcessor {
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings
        var page = settings.page
        page.crop = false
        page.deskew = .off
        page.rotate = .degrees(0)
        page.rotateBack = .degrees(0)
        return PageProcessor(page: page, calibration: .none, orientation: nil, image: settings.image)
    }

    @Test func aPencilNoteKeepsThePageGray() throws {
        // The threshold leaves the stroke white.
        let printed = pencilNote()
        let result = try processor().process(printed, side: .front)
        #expect(result.mode?.mode == .gray)
        #expect(result.mode?.reason.hasPrefix("faint marks") == true)
        #expect(try #require(result.lost).marks >= 1)
        #expect(result.page.kind == .gray)
    }

    @Test func showThroughAndPlainPrintStayMono() throws {
        let front = side(lines: 0...9)
        let plain = try processor().process(front, side: .front)
        #expect(plain.mode?.mode == .mono)
        #expect(plain.lost?.marks == 0)
        // The front's print, mirrored, at 0.8 of the paper.
        let back = side(lines: 0...9, level: 204, mirrored: true)
        let result = try processor().process(back, side: .back, frontPage: front)
        #expect(result.mode?.mode == .mono, "\(result.mode?.reason ?? "")")
        #expect(result.lost?.marks == 0)
    }

    /// Paper at 230 with a broken faint line at 0.8 of it across 1000 of
    /// the 1200 pixels, and with `bright`, a band 4 percent brighter beside
    /// it, as a fold leaves.
    private func lined(bright: Bool) -> RasterPage {
        let width = 1200, height = 1500
        var pixels = [UInt8](repeating: 230, count: width * height)
        for y in 700..<704 {
            for x in 100..<1100 where (x - 100) % 80 < 60 { pixels[y * width + x] = 184 }
        }
        if bright {
            for y in 706..<730 { for x in 100..<1100 { pixels[y * width + x] = 239 } }
        }
        return RasterPage(kind: .gray, width: width, height: height, resolution: 300, pixels: pixels)
    }

    @Test func aCreaseIsClearedAndARuledLineIsNot() throws {
        let crease = try processor().process(lined(bright: true), side: .front)
        let lost = try #require(crease.lost)
        #expect(lost.creases >= 10 && lost.marks == 0, "\(lost)")
        #expect(crease.mode?.mode == .mono)
        let ruled = try processor().process(lined(bright: false), side: .front)
        #expect(ruled.mode?.mode == .gray)
        #expect(try #require(ruled.lost).creases == 0)
    }

    @Test func aMarkBehindADeviationOfTheOtherSideIsCleared() throws {
        // The back's crease, at 0.92 of its paper: too light to count as
        // faint there, and 6 pixels off the front's, as a fold leaves it.
        let front = lined(bright: false)
        var pixels = [UInt8](repeating: 230, count: 1200 * 1500)
        for y in 706..<710 { for x in 0..<1200 { pixels[y * 1200 + x] = 212 } }
        let back = RasterPage(kind: .gray, width: 1200, height: 1500, resolution: 300, pixels: pixels)
        let p = try processor()
        let prepared = p.prepare(front, side: .front, front: nil)
        let otherSide = p.prepare(back, side: .back, front: nil)
        let result = p.finish(prepared, other: otherSide.tones)
        #expect(result.mode?.mode == .mono)
        #expect(try #require(result.lost).throughSheet >= 10)
    }

    @Test func anExplicitMonoBinarizesRegardless() throws {
        let printed = pencilNote()
        var p = try processor()
        var image = try #require(p.image)
        image.mode = .mono
        p = PageProcessor(page: p.page, calibration: .none, orientation: nil, image: image)
        let result = p.process(printed, side: .front)
        #expect(result.page.kind == .mono)
        #expect(result.lost == nil)
    }
}

@Suite struct BrightnessAndGamma {
    @Test func positiveBrightnessIsDarker() {
        // A ramp of strokes from 120 to 230 on paper at 250.
        let width = 600, height = 200
        var pixels = [UInt8](repeating: 250, count: width * height)
        for i in 0..<12 {
            for y in 50..<150 {
                for x in (40 + 45 * i)..<(43 + 45 * i) { pixels[y * width + x] = UInt8(120 + 10 * i) }
            }
        }
        let page = RasterPage(kind: .gray, width: width, height: height, resolution: 300, pixels: pixels)
        func black(_ b: Int, _ method: Settings.Binarize = .adaptive) -> Int {
            let mono = page.binarized(method, threshold: 165, brightness: b)
            return mono.pixels.reduce(0) { $0 + (8 - $1.nonzeroBitCount) }
        }
        let counts = [-5, 0, 5].map { black($0) }
        #expect(counts[0] < counts[1] && counts[1] < counts[2], "\(counts)")
        let fixed = [-5, 0, 5].map { black($0, .fixed) }
        #expect(fixed[0] < fixed[1] && fixed[1] < fixed[2], "\(fixed)")
    }

    @Test func gammaIsALookupTable() {
        let page = RasterPage(kind: .gray, width: 4, height: 1, resolution: 300, pixels: [0, 64, 128, 255])
        #expect(page.applyingGamma(2).pixels == [0, 128, 181, 255])
        #expect(page.applyingGamma(1).pixels == page.pixels)
        let mono = RasterPage(kind: .mono, width: 8, height: 1, resolution: 300, pixels: [0x0f])
        #expect(mono.applyingGamma(2).pixels == [0x0f])
    }
}

@Suite struct DespeckleAndEdges {
    /// A white 300 dpi black-and-white page, 1200 x 1500, with black
    /// rectangles (x, y, width, height).
    private func mono(_ boxes: [(Int, Int, Int, Int)]) -> RasterPage {
        let width = 1200, height = 1500, rowBytes = RasterPage.bytesPerRow(.mono, width)
        var bits = [UInt8](repeating: 0xff, count: rowBytes * height)
        for (x0, y0, w, h) in boxes {
            for y in y0..<(y0 + h) { for x in x0..<(x0 + w) { bits[y * rowBytes + x / 8] &= ~(0x80 >> UInt8(x % 8)) } }
        }
        return RasterPage(kind: .mono, width: width, height: height, resolution: 300, pixels: bits)
    }

    private func black(_ page: RasterPage, _ x: Int, _ y: Int) -> Bool {
        page.pixels[y * RasterPage.bytesPerRow(.mono, page.width) + x / 8] & (0x80 >> UInt8(x % 8)) == 0
    }

    @Test func specksGoAndPeriodsStay() {
        // Specks of 1, 2 x 2, and a period of 4 x 4 (16 px), and a glyph.
        let page = mono([(300, 300, 1, 1), (400, 300, 2, 2), (500, 300, 4, 4), (600, 300, 20, 30)])
        let (out, result) = Cleanup.clean(page, despeckle: 6, edgeFill: Length(millimeters: 0))
        #expect(result.specks == 2)
        #expect(!black(out, 300, 300) && !black(out, 400, 300))
        #expect(black(out, 501, 301) && black(out, 610, 310))
        #expect(Cleanup.clean(page, despeckle: 0, edgeFill: Length(millimeters: 0)).result.specks == 0)
    }

    @Test func theSheetsEdgeShadowGoesAndRulesStay() {
        // A shadow line 2 mm in from the left edge, 100 mm long; a rule of
        // the same size 30 mm in.
        let page = mono([(24, 200, 6, 1180), (354, 200, 6, 1180)])
        let (out, result) = Cleanup.clean(page, despeckle: 6, edgeFill: Length(millimeters: 1))
        #expect(result.borders == 1)
        #expect(!black(out, 26, 600))
        #expect(black(out, 356, 600))
    }

    @Test func theEdgesShadowGoesAndPrintNearTheEdgeStays() {
        // 1 mm is 12 px at 300 dpi. A shadow line 5 px deep along the top,
        // text starting 6 px below it, a blot in the margin at the left
        // edge, a picture running to the left edge, and a number 4 px above
        // the bottom edge.
        let page = mono([(0, 0, 1200, 5), (100, 11, 20, 30), (0, 700, 8, 8), (0, 900, 40, 40), (300, 1490, 20, 6)])
        let (out, _) = Cleanup.clean(page, despeckle: 0, edgeFill: Length(millimeters: 1))
        #expect((0..<1200).allSatisfy { x in (0..<12).allSatisfy { !black(out, x, $0) || (x >= 100 && x < 120) } })
        #expect(black(out, 110, 11) && black(out, 110, 40))
        #expect(!black(out, 3, 703))
        #expect(black(out, 0, 920) && black(out, 2, 902))
        #expect(black(out, 310, 1490) && black(out, 310, 1495))
    }

    @Test func onAColorPageTheShadowTakesThePaper() {
        // Tinted paper, a shadow 5 px deep along the top with a soft rim
        // below it, and a picture running to the left edge.
        let w = 200, h = 200
        var pixels = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                var c: [Double] = [200, 225, 240]
                if y < 5 { c = c.map { $0 * 0.5 } } else if y == 5 { c = c.map { $0 * 0.88 } }
                if x < 40, y >= 50, y < 90 { c = [30, 30, 30] }
                for k in 0..<3 { pixels[(y * w + x) * 3 + k] = UInt8(c[k].rounded()) }
            }
        }
        let page = RasterPage(kind: .rgb, width: w, height: h, resolution: 300, pixels: pixels)
        let out = Cleanup.clean(page, despeckle: 6, edgeFill: Length(millimeters: 1)).page
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(out.pixels[(y * w + x) * 3..<(y * w + x) * 3 + 3]) }
        #expect(pixel(100, 0) == [200, 225, 240] && pixel(100, 4) == [200, 225, 240] && pixel(100, 5) == [200, 225, 240])
        #expect(pixel(0, 60) == [30, 30, 30] && pixel(20, 70) == [30, 30, 30])
    }
}

@Suite struct StreakRepair {
    /// A front frame: backing above row 150 and beside the sheet, paper
    /// with lines of text, and columns scaled by `factor` (darkened by
    /// default) on the rows of `streaks` (columns, the rows they cover).
    private func frame(streaks: [(ClosedRange<Int>, Range<Int>)], factor: Double = 0.89) -> RasterPage {
        let width = 1000, height = 1300
        var pixels = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                var v = (y < 150 || x < 40 || x >= 960) ? 182.0 : 232.0
                if y >= 150 && x >= 40 && x < 960 && (y - 150) % 50 < 12 && (x / 13) % 3 != 2 && y > 300 { v = 30 }
                for (columns, rows) in streaks where columns.contains(x) && rows.contains(y) { v *= factor }
                for k in 0..<3 { pixels[(y * width + x) * 3 + k] = UInt8(v.rounded()) }
            }
        }
        return RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels)
    }

    @Test func dustIsRepairedAndDebrisInTheBackingIsNot() throws {
        let raw = frame(streaks: [(400...401, 0..<1300), (600...600, 0..<150), (800...805, 0..<1300)])
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let (out, result) = Streaks.repair(raw, outline: outline, side: .front)
        #expect(result.columns == [400, 401])
        #expect(result.gained == [400, 401])
        #expect(result.light.isEmpty)
        #expect(result.unconfirmed == 1)
        #expect(result.wide == 1)
        // Paper and text in the repaired columns match their neighbors.
        for y in [100, 250, 330, 900] {
            #expect(out.pixels[(y * 1000 + 400) * 3] == out.pixels[(y * 1000 + 398) * 3], "row \(y)")
        }
        // Everything else is untouched.
        #expect(out.pixels[(250 * 1000 + 600) * 3] == raw.pixels[(250 * 1000 + 600) * 3])
        #expect(out.pixels[(250 * 1000 + 802) * 3] == raw.pixels[(250 * 1000 + 802) * 3])
    }

    /// A short sheet fed at a steep slant: its top edge, across the frame,
    /// reaches lower than its bottom edge does, which leaves no rows of
    /// paper clear of both ends, and the frame as it was.
    @Test(arguments: [Side.front, .back])
    func aShortSlantedSheetLeavesNoRowsToMeasure(side: Side) {
        let raw = RasterPage(kind: .rgb, width: 1000, height: 400, resolution: 300,
                             pixels: [UInt8](repeating: 200, count: 1000 * 400 * 3))
        let outline = SheetOutline(width: 1000, height: 400, backing: 120, paper: 230, edges: [
            .top: EdgeLine(offset: 20, slope: 0.3, inliers: 50, candidates: 50),
            .bottom: EdgeLine(offset: 380, slope: -0.3, inliers: 50, candidates: 50),
        ])
        let (out, result) = Streaks.repair(raw, outline: outline, side: side)
        #expect(out.pixels == raw.pixels && result.columns.isEmpty)
    }

    @Test func aLightStreakIsNamed() throws {
        let raw = frame(streaks: [(500...500, 0..<1300)], factor: 1.09)
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let result = Streaks.repair(raw, outline: outline, side: .front).result
        #expect(result.columns == [500])
        #expect(result.light == [500])
    }

    /// A frame at 300 dpi of `side`: a sheet of 1100 rows (paper 232, lines
    /// of text) on the backing (182), before it on the front head's frame
    /// and after it on the back head's. `lines` are ruled along the feed
    /// (40) from 60 rows below the sheet's top to 60 above its bottom;
    /// `debris` darkens columns by 14 in the backing next to the sheet
    /// only (before it on the front, after it on the back), as dust that
    /// comes or goes with the sheet; `dust` scales columns over the whole
    /// frame, backing and sheet.
    /// `dashed` lines are ruled like `lines`, broken off for 40 rows of
    /// every 100, and `tint` scales columns per channel over the whole
    /// frame, as a wrong gain does.
    private func ruledFrame(side: Side, lines: [ClosedRange<Int>], dashed: [ClosedRange<Int>] = [],
                            debris: [ClosedRange<Int>] = [], dust: [(ClosedRange<Int>, Double)] = [],
                            tint: [(Int, [Double])] = []) -> RasterPage {
        let width = 1000, height = 1300
        let top = side == .front ? 150 : 0, bottom = top + 1100
        var pixels = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let onSheet = y >= top && y < bottom && x >= 40 && x < 960
                var v = onSheet ? 232.0 : 182
                if onSheet && (y - top) % 50 < 12 && (x / 13) % 3 != 2 && y > top + 150 && y < bottom - 150 { v = 30 }
                if onSheet && y >= top + 60 && y < bottom - 60 && lines.contains(where: { $0.contains(x) }) { v = 40 }
                if onSheet && y >= top + 60 && y < bottom - 60 && (y - top) % 100 < 60 && dashed.contains(where: { $0.contains(x) }) {
                    v = 40
                }
                if !onSheet && (side == .front ? y < top : y >= bottom) && debris.contains(where: { $0.contains(x) }) { v -= 14 }
                for (columns, factor) in dust where columns.contains(x) { v *= factor }
                let factors = tint.first { $0.0 == x }?.1 ?? [1, 1, 1]
                for k in 0..<3 { pixels[(y * width + x) * 3 + k] = UInt8(min(255, (v * factors[k]).rounded())) }
            }
        }
        return RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels)
    }

    /// Thin lines ruled along the feed (1 to 3 pixels) are print: they are
    /// left as they are, even where debris marks the backing in their
    /// columns, on either head.
    @Test(arguments: [Side.front, .back])
    func ruledLinesAlongTheFeedAreNotRepaired(side: Side) throws {
        let lines = [300...300, 452...453, 610...612, 760...761]
        let raw = ruledFrame(side: side, lines: lines, debris: [300...300, 452...453, 610...612])
        let outline = try #require(SheetDetector.detect(raw, side: side))
        let (out, result) = Streaks.repair(raw, outline: outline, side: side)
        #expect(result.columns.isEmpty)
        #expect(result.light.isEmpty)
        #expect(out.pixels == raw.pixels)
    }

    /// Dust on the glass darkens its column on the backing and the sheet
    /// alike: it is repaired, next to a ruled line over debris that is not.
    /// The gain is read from 8-bit values, so the column comes back
    /// within a count of its neighbors.
    @Test(arguments: [Side.front, .back])
    func dustThatCrossesTheBackingIsStillRepaired(side: Side) throws {
        let raw = ruledFrame(side: side, lines: [700...701], debris: [700...701], dust: [(500...500, 0.85)])
        let outline = try #require(SheetDetector.detect(raw, side: side))
        let (out, result) = Streaks.repair(raw, outline: outline, side: side)
        #expect(result.columns == [500])
        #expect(result.gained == [500])
        #expect(result.light.isEmpty)
        for y in [100, 400, 700, 1200] {
            #expect(abs(Int(out.pixels[(y * 1000 + 500) * 3]) - Int(out.pixels[(y * 1000 + 498) * 3])) <= 1, "row \(y)")
        }
        #expect(out.pixels[(600 * 1000 + 700) * 3] == raw.pixels[(600 * 1000 + 700) * 3])
    }

    /// Columns read light by a wrong gain from the calibration, each by
    /// its own share and per channel, at the edge of a dashed line ruled
    /// along the feed: column 521 is the line's first. Dividing by the
    /// gain brings the paper in those columns to the paper's level and
    /// keeps the line as dark as it is printed, in every band, where
    /// filling the columns in from their neighbors would lighten the line.
    @Test(arguments: [Side.front, .back])
    func aLineBesideALightColumnKeepsItsContrast(side: Side) throws {
        let raw = ruledFrame(side: side, lines: [], dashed: [521...523], tint: [(520, [1.03, 1.05, 1.04]), (521, [1.04, 1.09, 1.08])])
        let outline = try #require(SheetDetector.detect(raw, side: side))
        let (out, result) = Streaks.repair(raw, outline: outline, side: side)
        #expect(result.columns == [520, 521])
        #expect(result.gained == [520, 521])
        #expect(result.light == [520, 521])
        #expect(abs((result.shares[521] ?? 0) - 0.09) < 0.01)
        let top = side == .front ? 150 : 0
        func value(_ x: Int, _ y: Int, _ c: Int) -> Int { Int(out.pixels[(y * 1000 + x) * 3 + c]) }
        for band in 0..<9 {
            // A row in the band where the line is printed, and one in its
            // gap, both clear of the lines of text.
            let line = top + 113 + 100 * band, gap = top + 175 + 100 * band
            for c in 0..<3 {
                #expect(abs(value(521, line, c) - 40) <= 1, "band \(band) channel \(c)")
                #expect(abs(value(520, gap, c) - 232) <= 1 && abs(value(521, gap, c) - 232) <= 1, "band \(band) channel \(c)")
            }
        }
        // Print crossing the columns (the lines of text) keeps its level.
        #expect(abs(value(520, top + 300, 1) - 30) <= 1)
        // The line's other columns are not touched.
        #expect(out.pixels[((top + 113) * 1000 + 522) * 3] == raw.pixels[((top + 113) * 1000 + 522) * 3])
    }

    /// Dust that blocks most of the light leaves too little of the paper
    /// in its column to divide by: it is filled in from its neighbors.
    @Test func dustThatBlocksTheLightIsInterpolated() throws {
        let raw = ruledFrame(side: .front, lines: [], dust: [(500...500, 0.5)])
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let (out, result) = Streaks.repair(raw, outline: outline, side: .front)
        #expect(result.columns == [500])
        #expect(result.gained.isEmpty)
        #expect(result.interpolated == [500])
        for y in [100, 400, 700, 1200] {
            #expect(out.pixels[(y * 1000 + 500) * 3] == out.pixels[(y * 1000 + 498) * 3], "row \(y)")
        }
    }

    /// The light share decides whether the light columns show as a line:
    /// 3 percent does not, 8 percent does.
    @Test func aLightColumnShowsFromFivePercent() throws {
        let faint = ruledFrame(side: .front, lines: [], tint: [(500, [1.03, 1.03, 1.03])])
        let strong = ruledFrame(side: .front, lines: [], tint: [(500, [1.08, 1.08, 1.08])])
        for (raw, visible) in [(faint, false), (strong, true)] {
            let outline = try #require(SheetDetector.detect(raw, side: .front))
            let result = Streaks.repair(raw, outline: outline, side: .front).result
            #expect(result.light == [500])
            #expect(result.lightIsVisible == visible)
            #expect(result.lightNote?.contains(visible ? "8 percent light" : "3 percent light") == true)
            #expect(result.summary == "streaks corrected by gain at column 500 (\(visible ? "+8%" : "+3%"))")
        }
    }

    @Test func aCleanFrameIsLeftAlone() throws {
        let raw = frame(streaks: [])
        let outline = try #require(SheetDetector.detect(raw, side: .front))
        let (out, result) = Streaks.repair(raw, outline: outline, side: .front)
        #expect(result.columns.isEmpty && result.unconfirmed == 0)
        #expect(out.pixels == raw.pixels)
    }
}
