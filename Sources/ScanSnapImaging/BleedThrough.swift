// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import ScanSnapCore

/// `image.bleed_through`: print that shows through thin paper from the other
/// side is painted over with the paper (Docs/processing.md, "Show-through").
///
/// The test is the blank test's (`BlankDetector`): the other side is
/// mirrored the way that fits, a faint mark of this side is show-through
/// when most of it lies on the other side's print and it is at most
/// `showThroughRatio` as dark as that print. Print of this side's own that
/// lines up with print on the other side is as dark as that print and
/// stays. A mark found so is brought to the paper's level, pixel by pixel,
/// by scaling its channels, which keeps the paper's tint; a ring of one
/// pixel around it goes with it, for the soft edge.
public enum BleedThrough {
    /// Marks larger than this, at 300 dpi (25 mm square), are left
    /// alone: show-through of text and lines forms small marks, while a
    /// large faint area over the other side's print may be a pale part of
    /// this side's own picture.
    static let largestAt300 = 295 * 295

    /// Pages with less of their area on paper are left alone: show-through
    /// matters on letters and printouts, which are mostly paper, while on
    /// a page of pictures its pale details would be at risk. Text pages of
    /// the test scans had 0.98 and more, pages of advertisements 0.29 to
    /// 0.71.
    public static let minimumCoverage = 0.8

    /// Around a mark (its bounding box widened by this many pixels), this
    /// share of what is not faint must be at `paperLevel` of the paper or
    /// brighter.
    static let ringWidth = 3
    static let paperLevel = 0.93
    static let paperShare = 0.9

    public struct Result: Sendable, Equatable {
        /// Marks painted over.
        public var marks: Int
        /// Their share of the page.
        public var fraction: Double
    }

    /// `tones` and `output` (the same page before and after the white
    /// point) with the show-through of `other` removed. `other` is the
    /// other side's continuous-tone page, of the same size.
    public static func suppress(tones: RasterPage, output: RasterPage, other: RasterPage)
        -> (tones: RasterPage, output: RasterPage, result: Result) {
        let none = Result(marks: 0, fraction: 0)
        guard tones.kind != .mono, output.kind == tones.kind, output.width == tones.width,
              output.height == tones.height, other.kind != .mono, other.width == tones.width,
              other.height == tones.height else { return (tones, output, none) }
        let image = Luminance(tones)
        let w = tones.width, h = tones.height
        // One paper level for the page: the tones are flattened (or on
        // even tinted paper), and with a level per block, a large pale area
        // would read as paper inside and as faint fragments along its rim.
        let (_, paper) = BlankDetector.paperLevels(image, x0: 0, y0: 0, w: w, h: h, block: BlankDetector.block(tones.resolution))
        guard paper > 0 else { return (tones, output, none) }
        /// The luminance over the paper level at pixel `i`.
        func relative(_ i: Int) -> Double { image[i % w, i / w] / paper }
        var faint = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) { faint[i] = relative(i) < BlankDetector.faintLevel }
        let radius = max(1, Int((Double(BlankDetector.registrationAt300) * Double(tones.resolution) / 300).rounded()))
        let mirrored = BlankDetector.mirroredPrint(other, onto: faint, x0: 0, y0: 0, w: w, h: h, radius: radius)

        let scale = Double(tones.resolution) / 300
        let largest = Int(Double(largestAt300) * scale * scale)
        // Show-through lies on paper: around it, what is not faint is at
        // the paper's level. A fragment of a picture is surrounded by more
        // of the picture.
        func onPaper(_ component: [Int]) -> Bool {
            var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
            for i in component {
                minX = min(minX, i % w); maxX = max(maxX, i % w)
                minY = min(minY, i / w); maxY = max(maxY, i / w)
            }
            var around = 0, paperLike = 0
            for y in max(0, minY - ringWidth)...min(h - 1, maxY + ringWidth) {
                for x in max(0, minX - ringWidth)...min(w - 1, maxX + ringWidth) where !faint[y * w + x] {
                    around += 1
                    if relative(y * w + x) >= paperLevel { paperLike += 1 }
                }
            }
            return around > 0 && Double(paperLike) >= paperShare * Double(around)
        }
        var remove = [Bool](repeating: false, count: w * h)
        var seen = [Bool](repeating: false, count: w * h)
        var stack: [Int] = [], component: [Int] = []
        var marks = 0
        for start in 0..<(w * h) where faint[start] && !seen[start] {
            component.removeAll(keepingCapacity: true)
            stack.append(start)
            seen[start] = true
            while let i = stack.popLast() {
                component.append(i)
                let x = i % w, y = i / w
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let j = ny * w + nx
                        if faint[j] && !seen[j] {
                            seen[j] = true
                            stack.append(j)
                        }
                    }
                }
            }
            guard component.count <= largest, onPaper(component) else { continue }
            let onOther = component.reduce(0) { $0 + (mirrored.mask[$1] ? 1 : 0) }
            guard Double(onOther) >= BlankDetector.showThroughShare * Double(component.count) else { continue }
            let mine = BlankDetector.darkness(component.map(relative))
            let behind = mirrored.darkness(component, w: w, radius: radius)
            guard mine <= BlankDetector.showThroughRatio * behind else { continue }
            marks += 1
            for i in component { remove[i] = true }
        }
        guard marks > 0 else { return (tones, output, none) }
        let ring = Morphology.dilate(remove, w: w, h: h, radius: 1)

        var tonePixels = tones.pixels, outputPixels = output.pixels
        let channels = tones.kind == .rgb ? 3 : 1
        var count = 0
        for i in 0..<(w * h) where ring[i] {
            let level = relative(i)
            guard level < 1 && level > 0 else { continue }
            count += 1
            let scale = 1 / level
            for c in 0..<channels {
                let k = channels * i + c
                tonePixels[k] = UInt8(min(255, (Double(tonePixels[k]) * scale).rounded()))
                outputPixels[k] = UInt8(min(255, (Double(outputPixels[k]) * scale).rounded()))
            }
        }
        func page(_ pixels: [UInt8], like page: RasterPage) -> RasterPage {
            RasterPage(kind: page.kind, width: page.width, height: page.height, resolution: page.resolution, pixels: pixels)
        }
        return (page(tonePixels, like: tones), page(outputPixels, like: output),
                Result(marks: marks, fraction: Double(count) / Double(w * h)))
    }
}
