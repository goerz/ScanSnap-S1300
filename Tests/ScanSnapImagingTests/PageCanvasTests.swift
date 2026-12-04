// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

/// A frame at 100 dpi: a tinted card (`width` x `height` px, fed short side
/// first) on the gray backing, with a shadow line around it and, on the
/// front, a few lines of print.
private func card(width: Int = 600, height: Int = 350, print: Bool, side: Side) -> RasterPage {
    let frameW = 900, frameH = height + 200
    let top = side == .front ? 60 : 2
    let left = (frameW - width) / 2
    var pixels = [UInt8](repeating: 0, count: frameW * frameH * 3)
    for y in 0..<frameH {
        for x in 0..<frameW {
            let inside = x >= left && x < left + width && y >= top && y < top + height
            let rim = x >= left - 2 && x < left + width + 2 && y >= top - 2 && y < top + height + 2
            var rgb: (UInt8, UInt8, UInt8) = inside ? (235, 222, 190) : rim ? (110, 110, 110) : (180, 180, 180)
            if inside, print, y - top > 60, y - top < 300, x - left > 60, x - left < width - 60, (y - top) % 30 < 5 {
                rgb = (40, 40, 40)
            }
            let i = (y * frameW + x) * 3
            (pixels[i], pixels[i + 1], pixels[i + 2]) = rgb
        }
    }
    return RasterPage(kind: .rgb, width: frameW, height: frameH, resolution: 100, pixels: pixels)
}

@Suite struct FixedPageSize {
    private func settings(_ size: String) throws -> Settings {
        try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: [
            Override(path: "page.size", value: .string(size), option: "--set"),
            Override(path: "page.rotate", value: .integer(0), option: "--set"),
            Override(path: "page.rotate_back", value: .integer(0), option: "--set"),
        ]).settings
    }

    @Test func theSizeIsUprightUnlessOnlyTurnedFits() {
        let letter = PaperSize.named("letter")!
        let tolerance = Length(millimeters: 3)
        // A check (6 x 2.75 in) and a card fit upright.
        #expect(PageCanvas.size(letter, width: 600, height: 275, resolution: 100, tolerance: tolerance) == (850, 1100, false))
        // A letter sheet lying sideways fits only turned.
        #expect(PageCanvas.size(letter, width: 1100, height: 850, resolution: 100, tolerance: tolerance) == (1100, 850, true))
        // A page that fits neither way is cut as written.
        #expect(PageCanvas.size(letter, width: 1400, height: 1400, resolution: 100, tolerance: tolerance) == (850, 1100, false))
        // Within the tolerance a page counts as the size.
        #expect(PageCanvas.size(letter, width: 860, height: 1105, resolution: 100, tolerance: tolerance) == (850, 1100, false))
    }

    @Test func aPageIsCenteredOnWhiteOrCutAroundItsMiddle() {
        let gray = RasterPage(kind: .gray, width: 4, height: 2, resolution: 100, pixels: [1, 2, 3, 4, 5, 6, 7, 8])
        let placed = PageCanvas.place(gray, width: 6, height: 4)
        #expect(placed.pixels == [255, 255, 255, 255, 255, 255,
                                  255, 1, 2, 3, 4, 255,
                                  255, 5, 6, 7, 8, 255,
                                  255, 255, 255, 255, 255, 255])
        #expect(PageCanvas.place(gray, width: 2, height: 2).pixels == [2, 3, 6, 7])
        // Black and white stays black and white, padded with white (1).
        let mono = RasterPage(kind: .mono, width: 2, height: 1, resolution: 100, pixels: [0b0011_1111])
        let monoPlaced = PageCanvas.place(mono, width: 10, height: 3)
        #expect(monoPlaced.kind == .mono)
        #expect(monoPlaced.pixels == [0xFF, 0xFF, 0b1111_0011, 0xFF, 0xFF, 0xFF])
    }

    /// Nothing about the page differs from "auto" but the canvas: the
    /// paper, the blank verdict, the marks, and both sides centered alike.
    @Test func aSmallTintedCardIsAnalyzedAsWithAuto() throws {
        var results: [String: (front: ProcessedSide, back: ProcessedSide)] = [:]
        for size in ["auto", "letter"] {
            let s = try settings(size)
            let processor = PageProcessor(page: s.page, calibration: .none, orientation: nil, image: s.image)
            let prepared = processor.prepareSheet(front: card(print: true, side: .front), back: card(print: false, side: .back))
            let front = try #require(prepared.front), back = try #require(prepared.back)
            results[size] = (processor.finish(front, other: back.tones), processor.finish(back, other: front.tones))
        }
        let auto = try #require(results["auto"]), letter = try #require(results["letter"])
        for (a, l) in [(auto.front, letter.front), (auto.back, letter.back)] {
            #expect(a.background?.decision == l.background?.decision)
            #expect(a.background?.reason == l.background?.reason)
            #expect(a.blank == l.blank && a.ink == l.ink && a.streaks?.columns == l.streaks?.columns)
            #expect(l.page.width == 850 && l.page.height == 1100)
        }
        #expect(!auto.front.blank && auto.back.blank)
        // Both sides sit in the middle of the letter page.
        let w = auto.front.page.width, h = auto.front.page.height
        #expect(auto.back.page.width == w && auto.back.page.height == h)
        for side in [letter.front, letter.back] {
            let tones = side.tones
            func luminance(_ x: Int, _ y: Int) -> UInt8 { tones.pixels[(y * tones.width + x) * tones.components] }
            let x0 = (850 - w) / 2, y0 = (1100 - h) / 2
            #expect(luminance(x0 - 1, 550) == 255 && luminance(x0 + w, 550) == 255)
            #expect(luminance(x0 + 5, 550) < 250 && luminance(x0 + w - 6, 550) < 250)
            #expect(luminance(425, y0 - 1) == 255 && luminance(425, y0 + h) == 255)
        }
    }
}
