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
    static func accept(_ answer: String, run: MathRuns.Run, vision: [String], isWord: (String) -> Bool = { _ in false })
        -> (String?, String) {
        let parsed = LaTeXToUnicode.parse(MathRequests.cleaned(answer))
        if !parsed.unknown.isEmpty { return (nil, "unknown commands: " + parsed.unknown.map { "\\" + $0 }.joined(separator: " ")) }
        let text = LaTeXToUnicode.unicode(parsed.atoms)
        guard !text.isEmpty else { return (nil, "empty") }
        guard MathText.isAllowed(text) else { return (nil, "characters that cannot be mathematics") }
        let predicted = MathText.predictedPieces(parsed)
        guard MathText.fits(predicted: predicted, found: run.pieces.count) else {
            return (nil, "does not fit the ink: \(predicted) pieces predicted, \(run.pieces.count) found")
        }
        if vision.isEmpty {
            // Ink Vision skipped: logos, bullets, rules, and pictures read
            // as lone symbols, letters, or digits, and small print.
            guard MathText.hasLetterEvidence(parsed) else { return (nil, "no letter of a formula where Vision read nothing") }
            if MathText.hasWord(parsed) { return (nil, "words where Vision read nothing") }
        } else {
            // Fullwidth forms from Vision are replaced by a plain reading.
            if MathText.isOrdinaryPrint(vision.joined()), MathText.sameLettersAndDigits(vision.joined(), parsed) {
                return (nil, "the same letters and digits as Vision's, so Vision's text stays")
            }
            // Vision's text in another script or with mathematical symbols
            // is replaced even by plain Latin; ordinary print only by
            // something mathematical.
            if MathText.isOrdinaryPrint(vision.joined()), !MathText.isMathematical(parsed) {
                return (nil, "nothing mathematical, so Vision's plain text stays")
            }
            // A long word Vision read stays in the reading: a bullet before
            // a heading is not a formula.
            let letters = String(LaTeXToUnicode.unicode(parsed.atoms, spacing: false).lowercased().filter(\.isLetter))
            for token in vision where MathRuns.isOrdinary(token, isWord: isWord) {
                let word = token.lowercased().filter(\.isLetter)
                if word.count >= 4, !letters.contains(word) { return (nil, "Vision's word \"\(token)\" is not in the reading") }
            }
        }
        return (references(text), "accepted")
    }

    /// The model reads the II of a reference as Π: after §, and between
    /// § and capitals ("§ΠA"). Every Π of the numeral is taken as II.
    static func references(_ text: String) -> String {
        var result = text
        while true {
            let next = result.replacingOccurrences(of: "§(\\s?)((?:II)*)Π", with: "§$1$2II", options: .regularExpression)
            if next == result { return result }
            result = next
        }
    }

    /// A mixed run's reading merged into Vision's words (spec §3): the
    /// answer, converted as a whole, is aligned with Vision's characters,
    /// spaces aside. Each stretch where they differ belongs to the first
    /// Vision word it touches (or, where Vision has nothing, to the word it
    /// lies in, or stands as a new word between two). A word changes only
    /// if it is not an ordinary word and the model's version of it holds
    /// something mathematical; a word whose characters all fell in such a
    /// stretch goes. The line is discarded if it differs from Vision in
    /// more than a fifth of its ordinary words. Returns the run's words, or
    /// nil and why.
    static func mixed(_ answer: String, run: MathRuns.Run, words: [TextWord], isWord: (String) -> Bool) -> ([TextWord]?, String) {
        let parsed = LaTeXToUnicode.parse(answer)
        if !parsed.unknown.isEmpty { return (nil, "unknown commands: " + parsed.unknown.map { "\\" + $0 }.joined(separator: " ")) }
        let atoms = parsed.atoms.filter { $0.text != LaTeXToUnicode.functionApplication && !$0.text.allSatisfy(\.isWhitespace) }
        guard !atoms.isEmpty else { return (nil, "empty") }
        guard MathText.isAllowed(LaTeXToUnicode.unicode(parsed.atoms)) else { return (nil, "characters that cannot be mathematics") }
        let predicted = MathText.predictedPieces(parsed)
        guard MathText.fits(predicted: predicted, found: run.pieces.count) else {
            return (nil, "does not fit the ink: \(predicted) pieces predicted, \(run.pieces.count) found")
        }
        // Vision's characters, each with its word, and the model's atoms,
        // in the same canonical form.
        var vision: [(key: String, word: Int)] = []
        for (wi, word) in words.enumerated() {
            for c in word.text where !c.isWhitespace {
                vision.append((LaTeXToUnicode.canonical([LaTeXToUnicode.Atom(String(c), "")]).first?.text ?? String(c), wi))
            }
        }
        let model = LaTeXToUnicode.canonical(atoms).map { $0.level.isEmpty ? $0.text : $0.level + $0.text }
        let n = vision.count, m = model.count
        var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = vision[i].key == model[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        // Walk the alignment: matched atoms go to their word, stretches of
        // differences to the word they belong to.
        var atomsOf = [[Int]](repeating: [], count: words.count)
        var matchedChars = [Int](repeating: 0, count: words.count)
        var touched = Set<Int>()
        var inserted: [(after: Int?, atoms: [Int])] = []
        var hunkVision: [Int] = [], hunkModel: [Int] = []
        var previousWord: Int?, previousAtom: Int?
        // Words whose only change is a script added after them.
        var scripted = Set<Int>()
        func closeHunk(next: Int?) {
            defer { hunkVision = []; hunkModel = [] }
            guard !hunkVision.isEmpty || !hunkModel.isEmpty else { return }
            let hit = hunkVision.map { vision[$0].word }
            for w in hit { touched.insert(w) }
            if let first = hit.min() {
                atomsOf[first] += hunkModel
            } else if let p = previousWord, p == next {
                atomsOf[p] += hunkModel
                touched.insert(p)
            } else if let p = previousWord, let before = previousAtom,
                      atoms[hunkModel[0]].level.count > atoms[before].level.count {
                // A subscript or superscript Vision missed belongs to the
                // word before it.
                atomsOf[p] += hunkModel
                if !touched.contains(p) { scripted.insert(p) }
                touched.insert(p)
            } else {
                inserted.append((previousWord, hunkModel))
            }
        }
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, vision[i].key == model[j] {
                closeHunk(next: vision[i].word)
                atomsOf[vision[i].word].append(j)
                matchedChars[vision[i].word] += 1
                previousWord = vision[i].word
                previousAtom = j
                i += 1
                j += 1
            } else if j < m, i == n || table[i][j + 1] >= table[i + 1][j] {
                hunkModel.append(j)
                j += 1
            } else {
                hunkVision.append(i)
                i += 1
            }
        }
        closeHunk(next: nil)

        let ordinary = words.map { MathRuns.isOrdinary($0.text, isWord: isWord) }
        let ordinaryCount = ordinary.filter { $0 }.count
        let differing = touched.filter { ordinary[$0] && !scripted.contains($0) }.count
        if ordinaryCount > 0, Double(differing) > 0.2 * Double(ordinaryCount) {
            return (nil, "differs from Vision in \(differing) of \(ordinaryCount) ordinary words")
        }
        func parsedPart(_ indices: [Int]) -> LaTeXToUnicode.Parsed {
            LaTeXToUnicode.Parsed(atoms: indices.sorted().map { atoms[$0] }, unknown: [])
        }
        func render(_ indices: [Int]) -> (text: String, mathematical: Bool) {
            let part = parsedPart(indices)
            return (LaTeXToUnicode.unicode(part.atoms, spacing: false), MathText.isMathematical(part))
        }
        var out: [TextWord] = []
        var changed = 0
        for (wi, word) in words.enumerated() {
            // An ordinary word stays, unless all that changes is a script
            // after it ("a" in a_⟂).
            guard touched.contains(wi), !ordinary[wi] || scripted.contains(wi) else {
                out.append(word)
                continue
            }
            let (replacement, mathematical) = render(atomsOf[wi])
            let same = MathText.sameLettersAndDigits(word.text, parsedPart(atomsOf[wi]))
            if replacement.isEmpty, matchedChars[wi] == 0, !MathText.isOrdinaryPrint(word.text) {
                changed += 1  // all its characters were read differently, and they were no ordinary print
            } else if mathematical, !same, !replacement.isEmpty {
                out.append(TextWord(text: replacement, box: word.box))
                changed += 1
            } else {
                out.append(word)
            }
        }
        for (after, indices) in inserted {
            let (addition, _) = render(indices)
            // Where Vision read nothing, as in a formula run.
            guard MathText.hasLetterEvidence(parsedPart(indices)), !addition.isEmpty else { continue }
            let before = after.map { MathRuns.box(words[$0].box) }
            let nextIndex = after.map { $0 + 1 } ?? 0
            let next = nextIndex < words.count ? MathRuns.box(words[nextIndex].box) : nil
            let x0 = before?.x1 ?? run.box.x0, x1 = max(x0 + 4, next?.x0 ?? run.box.x1)
            let y0 = before?.y0 ?? next?.y0 ?? run.box.y0, y1 = before?.y1 ?? next?.y1 ?? run.box.y1
            out.append(TextWord(text: addition, box: MathRuns.Box(x0: x0, y0: y0, x1: x1, y1: y1).quad))
            changed += 1
        }
        guard changed > 0 else { return (nil, "no mathematical difference, so Vision's words stay") }
        out.sort { $0.box.topLeft.x < $1.box.topLeft.x }
        return (out, "accepted")
    }

    /// The refined text of one page. `gray` is the continuous-tone page
    /// the text was recognized on, at the same size. A region of `known`
    /// (a record of an earlier refinement) with the same box and kind is
    /// not read again: its answer is checked anew. `progress` is called
    /// before each reading with its number and the count, `record` after
    /// it with the region.
    public static func refine(_ text: PageText, gray: RasterPage, page number: Int, reader: any MathReader,
                              isWord: (String) -> Bool, known: [Region] = [],
                              progress: (Int, Int) -> Void = { _, _ in },
                              record: (Region) -> Void = { _ in }) async -> (text: PageText, regions: [Region]) {
        let runs = MathRuns(page: gray, text: text, isWord: isWord)
        let formulas = runs.runs.filter { $0.kind != .plain }
        var regions: [Region] = []
        var replacements: [(run: MathRuns.Run, text: String)] = []
        var failed: [MathRuns.Run] = []
        var mixedReplacements: [(run: MathRuns.Run, words: [TextWord])] = []
        for (index, run) in formulas.enumerated() {
            progress(index + 1, formulas.count)
            let vision = run.words.map { text.lines[$0.line].words[$0.word].text }
            let start = Date()
            let reading: MathReading, retried: Bool, seconds: Double
            if let earlier = known.first(where: { $0.box == run.box && $0.kind == run.kind }) {
                reading = earlier.answer.map { .text($0) } ?? .failed(earlier.reason.replacingOccurrences(of: "no reading: ", with: ""))
                (retried, seconds) = (earlier.retried, earlier.seconds)
            } else {
                (reading, retried) = await reader.reading(crop(runs, run), as: run.kind == .formula ? .formula : .line)
                seconds = Date().timeIntervalSince(start)
            }
            var region = Region(page: number, box: run.box, kind: run.kind, vision: vision.joined(separator: " "), answer: nil,
                                written: nil, reason: "", retried: retried, seconds: seconds)
            switch reading {
            case let .text(answer) where run.kind == .mixed:
                region.answer = answer
                let words = run.words.map { text.lines[$0.line].words[$0.word] }
                let (merged, reason) = mixed(answer, run: run, words: words, isWord: isWord)
                region.reason = reason
                if let merged {
                    region.written = merged.map(\.text).joined(separator: " ")
                    mixedReplacements.append((run, merged))
                } else {
                    failed.append(run)
                }
            case let .text(answer):
                region.answer = answer
                let (written, reason) = accept(answer, run: run, vision: vision, isWord: isWord)
                region.written = written
                region.reason = reason
                if let written { replacements.append((run, written)) } else { failed.append(run) }
            case let .retry(why), let .failed(why):
                region.reason = "no reading: " + why
                failed.append(run)
            }
            regions.append(region)
            record(region)
        }
        // Words in a script the page does not otherwise use are dropped
        // from runs that failed.
        let plainScripts = runs.runs.filter { $0.kind == .plain }.contains { run in
            run.words.contains { text.lines[$0.line].words[$0.word].text.unicodeScalars.contains(where: MathRuns.isOtherScript) }
        }
        return (apply(text, replacements: replacements, mixed: mixedReplacements, failed: plainScripts ? [] : failed), regions)
    }

    /// `text` with the runs' words replaced: the new text split at its
    /// spaces, the pieces sharing the run's box by their length.
    static func apply(_ text: PageText, replacements: [(run: MathRuns.Run, text: String)],
                      mixed: [(run: MathRuns.Run, words: [TextWord])] = [], failed: [MathRuns.Run]) -> PageText {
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
        for (run, words) in mixed {
            guard let li = run.line else { continue }
            for ref in run.words { removed[ref.line].insert(ref.word) }
            added[li] += words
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
