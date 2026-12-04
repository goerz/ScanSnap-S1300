// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

@Suite struct TextContrastSteps {
    @Test func theRunningMaximumMatchesTheObviousOne() {
        var state: UInt64 = 7
        func next() -> UInt8 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: state >> 33)
        }
        for (n, r) in [(1, 1), (5, 2), (17, 3), (40, 7), (100, 1)] {
            let values = (0..<n).map { _ in next() }
            var out = [UInt8](repeating: 0, count: n)
            TextContrast.maximum1D(values, count: n, radius: r, into: &out)
            let expected = (0..<n).map { i in values[max(0, i - r)...min(n - 1, i + r)].max()! }
            #expect(out == expected, "n \(n), r \(r)")
        }
    }

    /// Paper at 250 with three gray strokes, a large tinted box, and a
    /// stroke of text inside the box.
    private func page() -> RasterPage {
        let w = 200, h = 120
        var pixels = [UInt8](repeating: 250, count: w * h)
        for y in 10..<100 {
            for x in 20..<23 { pixels[y * w + x] = 130 }
            for x in 40..<42 { pixels[y * w + x] = 180 }
            for x in 60..<64 { pixels[y * w + x] = 60 }
        }
        for y in 20..<110 { for x in 100..<190 { pixels[y * w + x] = 200 } }
        for y in 40..<90 { for x in 140..<143 { pixels[y * w + x] = 120 } }
        return RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: pixels)
    }

    @Test func strokesOnPaperGetDarkerAndThePaperDoesNot() {
        let (out, result) = TextContrast.apply(page(), paper: 250)
        let w = 200
        func at(_ x: Int, _ y: Int) -> Int { Int(out.pixels[y * w + x]) }
        // The paper and the darkest stroke barely move.
        #expect(at(5, 5) == 250)
        #expect(at(30, 50) == 250)
        #expect(at(61, 50) <= 60 && at(61, 50) >= 10)
        // Gray strokes become clearly darker: 130 of 250 to about 68.
        #expect(at(21, 50) < 80)
        #expect(at(40, 50) < 140)
        // The box keeps its tone inside, and so does the stroke on it.
        #expect(at(120, 60) == 200)
        // No dark frame along the box's rim.
        #expect(at(100, 60) == 200 && at(103, 60) == 200 && at(189, 60) == 200 && at(120, 20) == 200)
        #expect(at(141, 60) == 120)
        #expect(result.darkened > 0)
    }

    /// Tinted paper at 150 with a texture of ±4 levels, wrinkles 10 levels
    /// darker, faint show-through at 0.88 of the paper, and two strokes.
    @Test func tintedTexturedPaperStaysAsItIs() {
        let w = 240, h = 160
        var state: UInt64 = 5
        var pixels = (0..<(w * h)).map { _ -> UInt8 in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(150 + Int(state >> 61) - 4)
        }
        for y in 0..<h { pixels[y * w + (y + 30) % w] = 140; pixels[y * w + (y + 31) % w] = 141 }
        for y in 30..<130 { for x in 150..<153 { pixels[y * w + x] = 132 } }
        for y in 20..<140 {
            for x in 60..<63 { pixels[y * w + x] = 50 }
            for x in 100..<102 { pixels[y * w + x] = 95 }
        }
        let original = RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: pixels)
        let (out, result) = TextContrast.apply(original, paper: 150)
        var changedPaper = 0, paperPixels = 0
        for y in 0..<h {
            for x in 0..<w where !(55..<68).contains(x) && !(95..<107).contains(x) {
                paperPixels += 1
                if out.pixels[y * w + x] != pixels[y * w + x] { changedPaper += 1 }
            }
        }
        #expect(changedPaper == 0, "\(changedPaper) of \(paperPixels) paper pixels changed")
        // The strokes get darker: 95 of 150 is ink.
        #expect(out.pixels[80 * w + 100] < 70)
        #expect(out.pixels[80 * w + 61] <= 50)
        #expect(result.darkened < 0.05)
    }

    @Test func colorKeepsItsHue() {
        let w = 40, h = 40
        var pixels = [UInt8](repeating: 250, count: w * h * 3)
        for y in 5..<35 { for x in 18..<21 { pixels[3 * (y * w + x)] = 60; pixels[3 * (y * w + x) + 1] = 90; pixels[3 * (y * w + x) + 2] = 200 } }
        let blue = RasterPage(kind: .rgb, width: w, height: h, resolution: 300, pixels: pixels)
        let (out, _) = TextContrast.apply(blue, paper: 250)
        let i = 3 * (20 * w + 19)
        let (r, g, b) = (Int(out.pixels[i]), Int(out.pixels[i + 1]), Int(out.pixels[i + 2]))
        #expect(b < 200 && b > r && b > g)
        // The channels kept their ratios within rounding.
        #expect(abs(Double(g) / Double(b) - 90.0 / 200) < 0.03)
        #expect(out.pixels[0] == 250)
    }

    @Test func aPhotographWithoutPaperIsNotTouched() {
        let w = 60, h = 60
        let pixels = (0..<(w * h)).map { UInt8(60 + ($0 % w) * 2) }
        let photo = RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: pixels)
        // The page's brightest values are far below the paper level given.
        #expect(TextContrast.apply(photo, paper: 250).page.pixels == pixels)
        #expect(PageProcessor.paperLevel(nil) == nil)
    }
}
