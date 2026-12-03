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
