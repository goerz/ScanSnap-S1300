// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The page processing at 150, 200, and 600 dpi, measured against 300 dpi:
// the raw frames of the kept session folders that SCANSNAP_FIXTURES names
// are resampled to each resolution and processed as a scan at that
// resolution would be. Only measurements are printed, nothing of the
// pages' content. Runs with SCANSNAP_RESOLUTIONS=1.

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
@testable import ScanSnapImaging
import ScanSnapMac

// Empty, as `make test` passes it when FIXTURES is not set, means unset.
private let fixtures = ProcessInfo.processInfo.environment["SCANSNAP_FIXTURES"].flatMap { $0.isEmpty ? nil : $0 }
private let enabled = ProcessInfo.processInfo.environment["SCANSNAP_RESOLUTIONS"] == "1"

/// `page` at `resolution`: an area average where it shrinks, linear
/// interpolation where it grows, one direction at a time.
func resampled(_ page: RasterPage, to resolution: Int) -> RasterPage {
    let scale = Double(resolution) / Double(page.resolution)
    let width = Int((Double(page.width) * scale).rounded()), height = Int((Double(page.height) * scale).rounded())
    let c = page.components
    // Weights of the source samples for each output sample along one axis.
    func weights(_ n: Int, _ m: Int) -> [[(Int, Double)]] {
        let s = Double(n) / Double(m)
        return (0..<m).map { i in
            if s >= 1 {
                let a = Double(i) * s, b = a + s
                var list: [(Int, Double)] = []
                var k = Int(a)
                while Double(k) < b, k < n {
                    let w = min(b, Double(k + 1)) - max(a, Double(k))
                    if w > 0 { list.append((k, w / s)) }
                    k += 1
                }
                return list
            }
            let x = (Double(i) + 0.5) * s - 0.5
            let k = max(0, min(n - 1, Int(x.rounded(.down))))
            let f = max(0, min(1, x - Double(k)))
            return k + 1 < n ? [(k, 1 - f), (k + 1, f)] : [(k, 1)]
        }
    }
    let wx = weights(page.width, width), wy = weights(page.height, height)
    var rows = [Double](repeating: 0, count: width * page.height * c)
    for y in 0..<page.height {
        for x in 0..<width {
            for ch in 0..<c {
                var sum = 0.0
                for (k, w) in wx[x] { sum += w * Double(page.pixels[(y * page.width + k) * c + ch]) }
                rows[(y * width + x) * c + ch] = sum
            }
        }
    }
    var pixels = [UInt8](repeating: 0, count: width * height * c)
    for y in 0..<height {
        for x in 0..<width {
            for ch in 0..<c {
                var sum = 0.0
                for (k, w) in wy[y] { sum += w * rows[(k * width + x) * c + ch] }
                pixels[(y * width + x) * c + ch] = UInt8(max(0, min(255, sum.rounded())))
            }
        }
    }
    return RasterPage(kind: page.kind, width: width, height: height, resolution: resolution, pixels: pixels)
}

@Suite(.enabled(if: enabled && fixtures != nil), .serialized) struct ProcessingAtOtherResolutions {
    @Test func measure() throws {
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings
        let processor = PageProcessor(page: settings.page, calibration: .none, orientation: VisionOrientation(), image: settings.image)
        let root = URL(filePath: fixtures!)
        var number = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() where name != "2026-12-03-211530" {
            guard let record = try? SessionRecord.read(root.appending(path: name)) else { continue }
            number += 1
            for sheet in Set(record.pages.map(\.sheet)).sorted() {
                let sides = record.pages.filter { $0.sheet == sheet }
                func raw(_ side: Side) -> RasterPage? {
                    sides.first { $0.side == side }.flatMap { try? RasterPage.readPPM($0.file, resolution: $0.resolution) }
                }
                let front = raw(.front), back = raw(.back)
                for dpi in [300, 150, 200, 600] {
                    let f = front.map { dpi == $0.resolution ? $0 : resampled($0, to: dpi) }
                    let b = back.map { dpi == $0.resolution ? $0 : resampled($0, to: dpi) }
                    let prepared = processor.prepareSheet(front: f, back: b)
                    for (side, page, other) in [(Side.front, prepared.front, prepared.back), (.back, prepared.back, prepared.front)] {
                        guard let page else { continue }
                        let r = processor.finish(page, other: other?.tones)
                        let mm = { (px: Int) in Double(px) / Double(dpi) * 25.4 }
                        let words = r.blank ? 0 : (try? VisionTextRecognizer().recognize(r.page, languages: nil))?.lines
                            .reduce(0) { $0 + $1.words.count } ?? -1
                        let streaks = r.streaks?.columns.map { $0 * 300 / dpi } ?? []
                        print(String(format: "res s%d sh%d %@ %3d: %.1f x %.1f mm, %+.2f° %@, %@ turned %d, bg %@, %@, blank %@ ink %.5f marks %d holes %d, streaks %@, specks %d borders %d, words %d",
                                     number, sheet, side.rawValue, dpi, mm(r.page.width), mm(r.page.height), r.geometry.angle,
                                     r.geometry.angleSource, r.geometry.snapped ?? "-", r.rotation,
                                     r.background.map { "\($0.decision)" } ?? "-", r.mode.map { $0.mode.rawValue } ?? "-",
                                     r.blank ? "Y" : "n", r.inkFraction, r.ink.marks, r.ink.holes, "\(streaks)",
                                     r.cleanup?.specks ?? -1, r.cleanup?.borders ?? -1, words))
                    }
                }
            }
        }
    }
}

@Suite struct ResolutionIndependence {
    /// A letter page at 300 dpi: lines of print and a dark picture over a
    /// fifth of the page.
    private func page() -> RasterPage {
        let w = 2550, h = 3300
        var pixels = [UInt8](repeating: 245, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                if (300..<1500).contains(y), (300..<1700).contains(x) {
                    pixels[y * w + x] = 60
                } else if (1800..<3000).contains(y), (300..<2250).contains(x), y % 50 < 12, (x / 40) % 4 != 3 {
                    pixels[y * w + x] = 30
                }
            }
        }
        return RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: pixels)
    }

    @Test func inkIsMeasuredAlikeAtEveryResolution() {
        let original = page()
        let reference = BlankDetector.measure(original)
        #expect(reference.fraction > 0.2)
        for dpi in [150, 200, 600] {
            let measure = BlankDetector.measure(resampled(original, to: dpi))
            #expect(abs(measure.fraction - reference.fraction) < 0.01, "\(dpi) dpi: \(measure.fraction) against \(reference.fraction)")
        }
    }

    /// Periods stay and specks go at every resolution: the limit of
    /// `image.despeckle` is the same area on paper.
    @Test func despeckleKeepsPeriodsAtEveryResolution() {
        // At 300 dpi: periods of 4 x 3 = 12 pixels, specks of 2 x 2 = 4.
        let w = 600, h = 300
        var pixels = [UInt8](repeating: 245, count: w * h)
        for i in 0..<10 {
            for (x0, y0, size) in [(40 + 50 * i, 80, (4, 3)), (40 + 50 * i, 200, (2, 2))] {
                for y in y0..<(y0 + size.1) { for x in x0..<(x0 + size.0) { pixels[y * w + x] = 0 } }
            }
        }
        let gray = RasterPage(kind: .gray, width: w, height: h, resolution: 300, pixels: pixels)
        for dpi in [150, 300, 600] {
            let page = (dpi == 300 ? gray : resampled(gray, to: dpi)).binarized(.fixed, threshold: 128, brightness: 0)
            let (_, result) = Cleanup.clean(page, despeckle: 6, edgeFill: Length(millimeters: 0))
            #expect(result.specks == 10, "\(dpi) dpi: \(result.specks) specks removed")
        }
    }
}
