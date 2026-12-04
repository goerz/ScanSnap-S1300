// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

@Suite struct BleedThroughRemoval {
    static let w = 400, h = 300

    /// Strokes 4 px wide and 60 px tall at `xs`, on paper at 240.
    private func page(_ strokes: [(x: Int, y: Int, level: UInt8)], rgb: Bool = false) -> RasterPage {
        let c = rgb ? 3 : 1
        var pixels = [UInt8](repeating: 240, count: Self.w * Self.h * c)
        if rgb { for i in 0..<(Self.w * Self.h) { pixels[3 * i + 2] = 200 } }  // a yellowish paper
        for s in strokes {
            for y in s.y..<(s.y + 60) {
                for x in s.x..<(s.x + 4) {
                    for k in 0..<c {
                        let paper = Double(pixels[c * (y * Self.w + x) + k])
                        pixels[c * (y * Self.w + x) + k] = UInt8(paper * Double(s.level) / 240)
                    }
                }
            }
        }
        return RasterPage(kind: rgb ? .rgb : .gray, width: Self.w, height: Self.h, resolution: 300, pixels: pixels)
    }

    private func mirroredX(_ x: Int) -> Int { Self.w - 4 - x }

    @Test func showThroughGoesAndOwnPrintStays() {
        let frontStrokes = [(x: 60, y: 40), (x: 100, y: 40), (x: 140, y: 120), (x: 180, y: 200)]
        let front = page(frontStrokes.map { ($0.x, $0.y, 30) })
        // The back: the front's strokes mirrored and faint, its own print
        // elsewhere, and one stroke of its own on top of the mirrored print.
        var strokes = frontStrokes.map { (x: mirroredX($0.x), y: $0.y, level: UInt8(190)) }
        strokes.append((x: 40, y: 200, level: 40))
        strokes.append((x: mirroredX(140), y: 120, level: 40))
        let back = page(strokes)
        let (tones, output, result) = BleedThrough.suppress(tones: back, output: back, other: front)
        func at(_ p: RasterPage, _ x: Int, _ y: Int) -> UInt8 { p.pixels[y * Self.w + x] }
        #expect(result.marks == 3)
        // The faint mirrored strokes are paper now.
        #expect(at(output, mirroredX(60) + 1, 60) >= 238)
        #expect(at(tones, mirroredX(180) + 2, 230) >= 238)
        // Print of the back's own stays, also where it lies on the front's.
        #expect(at(output, 41, 230) == 40)
        #expect(at(output, mirroredX(140) + 1, 150) == at(back, mirroredX(140) + 1, 150))
        // The paper is as it was.
        #expect(at(output, 300, 250) == 240)
    }

    @Test func tintedPaperKeepsItsTint() {
        let front = page([(60, 40, 30)], rgb: true)
        let back = page([(mirroredX(60), 40, 190)], rgb: true)
        let (_, output, result) = BleedThrough.suppress(tones: back, output: back, other: front)
        #expect(result.marks == 1)
        let i = 3 * (70 * Self.w + mirroredX(60) + 1)
        #expect(output.pixels[i] >= 238 && output.pixels[i + 2] >= 198 && output.pixels[i + 2] <= 202)
    }

    @Test func aLargeFaintAreaIsLeftAlone() {
        // A pale area 30 mm square on this side, dark print behind all of it.
        let w = 900, h = 700, side = 354, x0 = 100, y0 = 100
        var front = [UInt8](repeating: 240, count: w * h)
        var back = front
        for y in y0..<(y0 + side) {
            for x in x0..<(x0 + side) {
                back[y * w + x] = 190
                front[y * w + (w - 1 - x)] = 30
            }
        }
        let f = RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: front)
        let b = RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: back)
        #expect(BleedThrough.suppress(tones: b, output: b, other: f).result.marks == 0)
    }

    @Test func aPaleFragmentInsideAPictureIsLeftAlone() {
        // A picture area at 0.88 of the paper, with paler spots at 0.8 over
        // dark print of the other side.
        let w = 600, h = 400
        var front = [UInt8](repeating: 240, count: w * h)
        var back = front
        for y in 50..<250 { for x in 50..<350 { back[y * w + x] = 211 } }
        for y in 100..<120 { for x in 100..<104 { back[y * w + x] = 192; front[y * w + (w - 1 - x)] = 30 } }
        let f = RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: front)
        let b = RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: back)
        #expect(BleedThrough.suppress(tones: b, output: b, other: f).result.marks == 0)
    }

    @Test func withoutPrintBehindNothingChanges() {
        let front = page([])
        let back = page([(200, 100, 190)])
        let (_, output, result) = BleedThrough.suppress(tones: back, output: back, other: front)
        #expect(result.marks == 0)
        #expect(output.pixels == back.pixels)
    }
}
