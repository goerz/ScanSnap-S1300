// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// `ocr.refine = "math"` for one page: formula runs are read by the model
/// and replace Vision's reading where the answer passes the checks of
/// spec §3.
public enum MathRefiner {
    /// The record of one region read.
    public struct Region: Codable, Equatable, Sendable {
        public var page: Int
        public var box: MathRuns.Box
        public var kind: MathRuns.Kind
        /// What Vision had there.
        public var vision: String
        /// The model's answer, as it came.
        public var answer: String?
        /// What the text layer holds now, or nil where Vision's words stay.
        public var written: String?
        /// Why: "accepted", or why not.
        public var reason: String
        public var retried: Bool = false
        public var seconds: Double = 0
    }

    /// The margin around a crop, in pixels at 300 dpi.
    static let marginAt300 = 12

    /// The crop of `run`, with the ink of every other piece painted out
    /// with the paper (and a ring of one pixel around it, for its soft
    /// edge).
    public static func crop(_ runs: MathRuns, _ run: MathRuns.Run) -> RasterPage {
        let page = runs.page
        let margin = max(2, marginAt300 * page.resolution / 300)
        let x0 = max(0, run.box.x0 - margin), y0 = max(0, run.box.y0 - margin)
        let x1 = min(page.width, run.box.x1 + margin), y1 = min(page.height, run.box.y1 + margin)
        let own = Set(run.pieces.map { runs.pieces[$0].label })
        let w = x1 - x0, h = y1 - y0
        var pixels = [UInt8](repeating: runs.paper, count: w * h)
        for y in y0..<y1 {
            for x in x0..<x1 {
                var foreign = false
                for dy in -1...1 where !foreign {
                    for dx in -1...1 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < page.width, ny >= 0, ny < page.height else { continue }
                        let label = runs.labels[ny * page.width + nx]
                        if label != 0, !own.contains(label) {
                            foreign = true
                            break
                        }
                    }
                }
                let ownPixel = own.contains(runs.labels[y * page.width + x])
                pixels[(y - y0) * w + x - x0] = foreign && !ownPixel ? runs.paper : page.pixels[y * page.width + x]
            }
        }
        return RasterPage(kind: .gray, width: w, height: h, resolution: page.resolution, pixels: pixels)
    }

    /// Checks a formula run's reading. Returns the text to write, or nil
    /// and the reason.
    static func accept(_ answer: String, run: MathRuns.Run, vision: [String]) -> (String?, String) {
        let parsed = LaTeXToUnicode.parse(MathRequests.cleaned(answer))
        if !parsed.unknown.isEmpty { return (nil, "unknown commands: " + parsed.unknown.map { "\\" + $0 }.joined(separator: " ")) }
        let text = LaTeXToUnicode.unicode(parsed.atoms)
        guard !text.isEmpty else { return (nil, "empty") }
        guard MathText.isAllowed(text) else { return (nil, "characters that cannot be mathematics") }
        let predicted = MathText.predictedPieces(parsed)
        guard MathText.fits(predicted: predicted, found: run.pieces.count) else {
            return (nil, "does not fit the ink: \(predicted) pieces predicted, \(run.pieces.count) found")
        }
        let latin = !vision.isEmpty && vision.allSatisfy(MathRuns.isPlainLatin)
        if latin, !MathText.isMathematical(parsed) { return (nil, "nothing mathematical, so Vision's plain text stays") }
        return (text, "accepted")
    }

    /// The refined text of one page. `gray` is the continuous-tone page
    /// the text was recognized on, at the same size. `progress` is called
    /// before each reading with its number and the count.
    public static func refine(_ text: PageText, gray: RasterPage, page number: Int, reader: any MathReader,
                              isWord: (String) -> Bool,
                              progress: (Int, Int) -> Void = { _, _ in }) async -> (text: PageText, regions: [Region]) {
        let runs = MathRuns(page: gray, text: text, isWord: isWord)
        let formulas = runs.runs.filter { $0.kind == .formula }
        var regions: [Region] = []
        var replacements: [(run: MathRuns.Run, text: String)] = []
        var failed: [MathRuns.Run] = []
        for (index, run) in formulas.enumerated() {
            progress(index + 1, formulas.count)
            let vision = run.words.map { text.lines[$0.line].words[$0.word].text }
            let start = Date()
            let (reading, retried) = await reader.reading(crop(runs, run), as: .formula)
            var region = Region(page: number, box: run.box, kind: .formula, vision: vision.joined(separator: " "), answer: nil,
                                written: nil, reason: "", retried: retried, seconds: Date().timeIntervalSince(start))
            switch reading {
            case let .text(answer):
                region.answer = answer
                let (written, reason) = accept(answer, run: run, vision: vision)
                region.written = written
                region.reason = reason
                if let written { replacements.append((run, written)) } else { failed.append(run) }
            case let .retry(why), let .failed(why):
                region.reason = "no reading: " + why
                failed.append(run)
            }
            regions.append(region)
        }
        // Words in a script the page does not otherwise use are dropped
        // from runs that failed.
        let plainScripts = runs.runs.filter { $0.kind == .plain }.contains { run in
            run.words.contains { text.lines[$0.line].words[$0.word].text.unicodeScalars.contains(where: MathRuns.isOtherScript) }
        }
        return (apply(text, replacements: replacements, failed: plainScripts ? [] : failed), regions)
    }

    /// `text` with the runs' words replaced: the new text split at its
    /// spaces, the pieces sharing the run's box by their length.
    static func apply(_ text: PageText, replacements: [(run: MathRuns.Run, text: String)], failed: [MathRuns.Run]) -> PageText {
        var lines = text.lines
        var removed = [Set<Int>](repeating: [], count: lines.count)
        var added = [[TextWord]](repeating: [], count: lines.count)
        var own: [TextLine] = []
        for (run, written) in replacements {
            let words = placed(written, in: run.box)
            if let li = run.line {
                for ref in run.words { removed[ref.line].insert(ref.word) }
                added[li] += words
            } else {
                own.append(TextLine(text: words.map(\.text).joined(separator: " "), confidence: 1, box: run.box.quad, words: words))
            }
        }
        for run in failed {
            for ref in run.words where lines[ref.line].words[ref.word].text.unicodeScalars.contains(where: MathRuns.isOtherScript) {
                removed[ref.line].insert(ref.word)
            }
        }
        for li in lines.indices where !removed[li].isEmpty || !added[li].isEmpty {
            var words = lines[li].words.enumerated().filter { !removed[li].contains($0.offset) }.map(\.element) + added[li]
            words.sort { $0.box.topLeft.x < $1.box.topLeft.x }
            lines[li].words = words
            lines[li].text = words.map(\.text).joined(separator: " ")
        }
        lines.removeAll { $0.words.isEmpty }
        lines += own
        lines.sort { ($0.box.topLeft.y, $0.box.topLeft.x) < ($1.box.topLeft.y, $1.box.topLeft.x) }
        return PageText(width: text.width, height: text.height, resolution: text.resolution, source: text.source, lines: lines)
    }

    /// Words of `text` (split at spaces) sharing `box` by their length.
    static func placed(_ text: String, in box: MathRuns.Box) -> [TextWord] {
        let parts = text.split(separator: " ").map(String.init)
        let total = parts.reduce(0) { $0 + $1.count } + max(0, parts.count - 1)
        guard total > 0 else { return [] }
        let unit = Double(box.width) / Double(total)
        var x = Double(box.x0)
        var words: [TextWord] = []
        for part in parts {
            let width = unit * Double(part.count)
            words.append(TextWord(text: part, box: TextQuad(x: x, y: Double(box.y0), width: width, height: Double(box.height))))
            x += width + unit
        }
        return words
    }
}
