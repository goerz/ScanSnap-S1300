// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

@Suite struct DustRemoval {
    static let w = 300, h = 200

    /// A smooth gradient with grain of ±3 levels, as a photo print's sky.
    private func photo(_ draw: (inout [UInt8]) -> Void = { _ in }) -> RasterPage {
        var state: UInt64 = 11
        var pixels = (0..<(Self.w * Self.h)).map { i -> UInt8 in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let grain = Int(state >> 61) - 3
            return UInt8(120 + (i % Self.w) / 5 + grain)
        }
        draw(&pixels)
        return RasterPage(kind: .gray, width: Self.w, height: Self.h, resolution: 300, pixels: pixels)
    }

    private func box(_ p: inout [UInt8], _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ v: UInt8) {
        for y in y0..<y1 { for x in x0..<x1 { p[y * Self.w + x] = v } }
    }

    @Test func specksGoAndDetailStays() {
        let page = photo { p in
            box(&p, 50, 50, 52, 52, 20)     // a dark speck, 2 x 2
            box(&p, 100, 60, 104, 63, 250)  // a light speck, 4 x 3
            box(&p, 150, 70, 156, 76, 30)   // a larger dark speck, 6 x 6
            box(&p, 20, 120, 280, 122, 40)  // a thin line: long, so not a speck
            box(&p, 200, 140, 220, 160, 30) // a dot 1.7 mm across: too large
        }
        let (out, result) = Dust.clean(page)
        func at(_ x: Int, _ y: Int) -> Int { Int(out.pixels[y * Self.w + x]) }
        let around = { (x: Int) in 120 + x / 5 }
        #expect(result.specks == 3)
        #expect(abs(at(50, 50) - around(50)) <= 8)
        #expect(abs(at(101, 61) - around(101)) <= 8)
        #expect(abs(at(152, 72) - around(152)) <= 8)
        #expect(at(100, 121) == 40)
        #expect(at(210, 150) == 30)
    }

    @Test func punctuationNextToLettersIsNotDust() {
        // A "letter" 6 x 30 px with strokes wider than the element, and a
        // period of 3 x 3 px 6 px to its right.
        let page = photo { p in
            box(&p, 100, 100, 108, 130, 20)
            box(&p, 114, 127, 117, 130, 20)
        }
        #expect(Dust.clean(page).result.specks == 0)
    }

    @Test func grainAloneIsNotDust() {
        let page = photo()
        #expect(Dust.clean(page).result.specks == 0)
    }

    @Test func busyDetailIsNotDust() {
        // A checkerboard of 3 px squares, 60 levels apart: texture, not specks.
        let page = photo { p in
            for y in 0..<Self.h { for x in 0..<Self.w where (x / 3 + y / 3) % 2 == 0 { p[y * Self.w + x] = 90 } }
        }
        #expect(Dust.clean(page).result.specks == 0)
        // Even a mark far darker than the texture stays: in a textured area
        // it cannot be told from the print's own detail.
        var marked = page.pixels
        for (x, y) in [(100, 100), (101, 100), (100, 101), (101, 101)] { marked[y * Self.w + x] = 0 }
        let speck = RasterPage(kind: .gray, width: Self.w, height: Self.h, resolution: 300, pixels: marked)
        #expect(Dust.clean(speck).result.specks == 0)
    }

    @Test func singlePixelsAreGrain() {
        let page = photo { p in p[50 * Self.w + 50] = 10 }
        #expect(Dust.clean(page).result.specks == 0)
    }
}
