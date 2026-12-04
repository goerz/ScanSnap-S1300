// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Testing
@testable import ScanSnapCore

/// The reduction of gray and color pages to a lower resolution.
@Suite struct Reduction {
    private func gray(_ width: Int, _ height: Int, _ value: (Int, Int) -> UInt8) -> RasterPage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = value(x, y) } }
        return RasterPage(kind: .gray, width: width, height: height, resolution: 300, pixels: pixels)
    }

    private func stats(_ page: RasterPage) -> (mean: Double, deviation: Double) {
        let values = page.pixels.map(Double.init)
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)
        return (mean, variance.squareRoot())
    }

    @Test func aScreenBecomesAnEvenTone() {
        // A checkerboard of single pixels and a line screen of two, the
        // finest patterns a 300 dpi scan holds. Sampled at 200 dpi, both
        // would keep their full contrast.
        let checkerboard = gray(300, 300) { x, y in (x + y) % 2 == 0 ? 0 : 255 }.reduced(to: 200)
        #expect(checkerboard.width == 200 && checkerboard.height == 200 && checkerboard.resolution == 200)
        #expect(abs(stats(checkerboard).mean - 127.5) < 1)
        #expect(stats(checkerboard).deviation < 2)
        let lines = gray(300, 300) { x, _ in x % 2 == 0 ? 0 : 255 }.reduced(to: 200)
        #expect(abs(stats(lines).mean - 127.5) < 1)
        #expect(stats(lines).deviation < 12)
        // In color, each channel on its own.
        var rgb = [UInt8](repeating: 0, count: 300 * 300 * 3)
        for i in 0..<(300 * 300) where (i % 300 + i / 300) % 2 == 0 { rgb[3 * i] = 255; rgb[3 * i + 2] = 255 }
        let color = RasterPage(kind: .rgb, width: 300, height: 300, resolution: 300, pixels: rgb).reduced(to: 150)
        #expect(color.width == 150 && color.kind == .rgb)
        // Inside the border, where the average has neighbors on all sides.
        let inside = (1..<149).flatMap { y in (1..<149).map { y * 150 + $0 } }
        let channels = (0..<3).map { c in Set(inside.map { color.pixels[3 * $0 + c] }) }
        #expect(channels[0].isSubset(of: 127...128) && channels[1] == [0] && channels[2].isSubset(of: 127...128))
        // A flat tone stays exactly as it is, also at the borders.
        #expect(Set(gray(301, 7) { _, _ in 77 }.reduced(to: 200).pixels) == [77])
    }

    @Test func monoPagesAndLowerResolutionsStayAsTheyAre() {
        let mono = gray(16, 2) { x, _ in x < 8 ? 0 : 255 }.toMono(threshold: 128)
        #expect(mono.reduced(to: 150).resolution == 300 && mono.reduced(to: 150).pixels == mono.pixels)
        let page = gray(30, 20) { x, y in UInt8(x * y % 256) }
        for resolution in [300, 600] {
            #expect(page.reduced(to: resolution).pixels == page.pixels && page.reduced(to: resolution).resolution == 300)
        }
    }
}
