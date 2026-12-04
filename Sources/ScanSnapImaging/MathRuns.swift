// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// The runs of a page for `ocr.refine = "math"` (Docs/configuration.md,
/// `ocr.refine`): the ink of one text line between two wide gaps, with the
/// Vision words that lie on it, classified as a formula run, a mixed run, or
/// plain text.
public struct MathRuns: Sendable {
    /// A connected piece of ink, in page pixels.
    public struct Piece: Sendable, Equatable {
        public var x0: Int, y0: Int, x1: Int, y1: Int  // x1, y1 exclusive
        public var area: Int
        public var label: Int32
        public var width: Int { x1 - x0 }
        public var height: Int { y1 - y0 }
        var centerY: Double { Double(y0 + y1) / 2 }
    }

    public struct Box: Sendable, Equatable, Codable {
        public var x0: Int, y0: Int, x1: Int, y1: Int
        public init(x0: Int, y0: Int, x1: Int, y1: Int) {
            self.x0 = x0
            self.y0 = y0
            self.x1 = x1
            self.y1 = y1
        }

        public var width: Int { x1 - x0 }
        public var height: Int { y1 - y0 }
        public var quad: TextQuad { TextQuad(x: Double(x0), y: Double(y0), width: Double(width), height: Double(height)) }
    }

    public struct WordRef: Sendable, Hashable {
        public var line: Int
        public var word: Int
    }

    public enum Kind: String, Sendable, Codable {
        case formula
        case mixed
        case plain
    }

    public struct Run: Sendable {
        public var box: Box
        /// Indices into `pieces`.
        public var pieces: [Int]
        /// The Vision words that lie on the run: line and word index.
        public var words: [WordRef]
        /// The Vision line of the run's first word, or nil where Vision read
        /// nothing there.
        public var line: Int? { words.first?.line }
        public var kind: Kind
        /// The line's height, for gaps and placement.
        public var lineHeight: Int
    }

    public let page: RasterPage
    public let text: PageText
    public let pieces: [Piece]
    /// The label of every pixel's piece, 0 for paper.
    public let labels: [Int32]
    public let runs: [Run]
    /// The paper's level on the page.
    public let paper: UInt8

    /// Ink is darker than this share of the paper.
    static let inkShare = 0.6
    /// A piece is small (an accent, a dot, a comma) below this share of the
    /// typical line height, in both directions.
    static let smallShare = 0.25
    /// A run ends at a gap wider than this share of the line height.
    static let gapShare = 0.6

    /// Finds the runs of `page` (the gray page the text was recognized
    /// on, at the same size) and classifies them with `isWord`.
    public init(page: RasterPage, text: PageText, isWord: (String) -> Bool) {
        let gray = page.kind == .rgb ? page.toGray() : page
        self.page = gray
        self.text = text
        let (pieces, labels) = Self.pieces(gray)
        paper = Self.paperLevel(gray)
        self.pieces = pieces
        self.labels = labels
        runs = Self.runs(pieces: pieces, text: text, width: gray.width, height: gray.height, isWord: isWord)
    }

    // MARK: Ink

    static func paperLevel(_ page: RasterPage) -> UInt8 {
        guard !page.pixels.isEmpty else { return 255 }
        var sample: [UInt8] = []
        for i in stride(from: 0, to: page.pixels.count, by: 97) { sample.append(page.pixels[i]) }
        sample.sort()
        return sample[Int(0.9 * Double(sample.count - 1))]
    }

    static func pieces(_ page: RasterPage) -> ([Piece], [Int32]) {
        let w = page.width, h = page.height
        guard page.kind == .gray, w > 0, h > 0 else { return ([], []) }
        let paper = Double(paperLevel(page))
        let limit = UInt8(max(1, min(255, inkShare * paper)))
        var labels = [Int32](repeating: 0, count: w * h)
        var pieces: [Piece] = []
        var stack: [Int] = []
        for start in 0..<(w * h) where page.pixels[start] < limit && labels[start] == 0 {
            let label = Int32(pieces.count + 1)
            var piece = Piece(x0: start % w, y0: start / w, x1: start % w + 1, y1: start / w + 1, area: 0, label: label)
            labels[start] = label
            stack.append(start)
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                piece.area += 1
                piece.x0 = min(piece.x0, x); piece.x1 = max(piece.x1, x + 1)
                piece.y0 = min(piece.y0, y); piece.y1 = max(piece.y1, y + 1)
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let j = ny * w + nx
                        if labels[j] == 0 && page.pixels[j] < limit {
                            labels[j] = label
                            stack.append(j)
                        }
                    }
                }
            }
            pieces.append(piece)
        }
        return (pieces, labels)
    }

    // MARK: Lines and runs

    static func box(_ quad: TextQuad) -> Box {
        let xs = [quad.topLeft.x, quad.topRight.x, quad.bottomLeft.x, quad.bottomRight.x]
        let ys = [quad.topLeft.y, quad.topRight.y, quad.bottomLeft.y, quad.bottomRight.y]
        return Box(x0: Int(xs.min()!.rounded(.down)), y0: Int(ys.min()!.rounded(.down)),
                   x1: Int(xs.max()!.rounded(.up)), y1: Int(ys.max()!.rounded(.up)))
    }

    static func union(_ b: Box, _ p: Piece) -> Box {
        Box(x0: min(b.x0, p.x0), y0: min(b.y0, p.y0), x1: max(b.x1, p.x1), y1: max(b.y1, p.y1))
    }

    static let empty = Box(x0: Int.max, y0: Int.max, x1: Int.min, y1: Int.min)

    /// Lines are found in the ink, since Vision's lines can span two rows
    /// of a table and skip formulas entirely; its words are then placed on
    /// the runs they overlap.
    static func runs(pieces: [Piece], text: PageText, width: Int, height pageHeight: Int, isWord: (String) -> Bool) -> [Run] {
        guard !pieces.isEmpty else { return [] }
        let heights = text.lines.map { box($0.box).height }.sorted()
        let typical = heights.isEmpty ? max(8, 40 * text.resolution / 300) : max(8, heights[heights.count / 2])
        let smallLimit = Double(typical) * smallShare
        // Small are dots, commas, and accents, and flat strokes no wider
        // than a letter or two: the bar over a letter, and also a minus,
        // which then goes with the letters beside it.
        func isSmall(_ p: Piece) -> Bool {
            Double(max(p.width, p.height)) < smallLimit
                || (Double(p.height) <= 0.15 * Double(typical) && Double(p.width) <= 1.2 * Double(typical))
        }
        // Specks far smaller than a dot are left out.
        let speck = max(2, typical / 25)

        // Large pieces side by side form a line when their centers differ
        // by less than 0.6 of the taller one's height, or they overlap in
        // height by half the smaller one's: a superscript or subscript
        // stays with its base, while the hat or the subscript of one table
        // row does not reach the next. (Rows so tight that a subscript of
        // one touches a superscript of the next still merge.)
        let large = pieces.indices.filter { !isSmall(pieces[$0]) }.sorted { pieces[$0].x0 < pieces[$1].x0 }
        var parent = Array(0..<large.count)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        let reach = Int(1.5 * Double(typical))
        for a in large.indices {
            let p = pieces[large[a]]
            var b = a + 1
            while b < large.count, pieces[large[b]].x0 <= p.x1 + reach {
                let q = pieces[large[b]]
                let overlap = min(p.y1, q.y1) - max(p.y0, q.y0)
                if abs(p.centerY - q.centerY) < 0.6 * Double(max(p.height, q.height))
                    || Double(overlap) >= 0.5 * Double(min(p.height, q.height)) {
                    parent[root(b)] = root(a)
                }
                b += 1
            }
        }
        var lineOf = [Int](repeating: -1, count: pieces.count)
        var members: [[Int]] = []
        var lineIndex: [Int: Int] = [:]
        for a in large.indices {
            let r = root(a)
            if lineIndex[r] == nil {
                lineIndex[r] = members.count
                members.append([])
            }
            members[lineIndex[r]!].append(large[a])
            lineOf[large[a]] = lineIndex[r]!
        }

        // Small pieces (accents, dots, commas) go to the line of the large
        // piece nearest to them: the hat of a capital lies halfway between
        // two rows of a table, but next to its letter.
        for (index, piece) in pieces.enumerated() where isSmall(piece) && max(piece.width, piece.height) >= speck {
            var best: (Int, Double)?
            var lo = 0, hi = large.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if pieces[large[mid]].x0 < piece.x0 - 3 * typical { lo = mid + 1 } else { hi = mid }
            }
            var k = lo
            while k < large.count, pieces[large[k]].x0 <= piece.x1 + typical {
                let q = pieces[large[k]]
                let dx = max(0, max(q.x0 - piece.x1, piece.x0 - q.x1))
                let dy = max(0, max(q.y0 - piece.y1, piece.y0 - q.y1))
                let d = hypot(Double(dx), Double(dy))
                if best == nil || d < best!.1 { best = (large[k], d) }
                k += 1
            }
            if let (other, d) = best, d < Double(typical) {
                lineOf[index] = lineOf[other]
                members[lineOf[other]].append(index)
            }
        }

        // Runs: the pieces of a line, split at wide gaps. Small pieces
        // count, so that a comma or a centered dot bridges its gap.
        var runs: [Run] = []
        for line in members {
            var lineBox = empty
            for i in line where !isSmall(pieces[i]) { lineBox = union(lineBox, pieces[i]) }
            let height = max(typical, lineBox.height)
            let sorted = line.sorted { pieces[$0].x0 < pieces[$1].x0 }
            var groups: [[Int]] = [[sorted[0]]]
            var right = pieces[sorted[0]].x1
            for index in sorted.dropFirst() {
                let p = pieces[index]
                if Double(p.x0 - right) > gapShare * Double(height) { groups.append([]) }
                groups[groups.count - 1].append(index)
                right = max(right, p.x1)
            }
            for group in groups where group.contains(where: { !isSmall(pieces[$0]) }) {
                var b = empty
                for i in group { b = union(b, pieces[i]) }
                runs.append(Run(box: b, pieces: group, words: [], kind: .plain, lineHeight: height))
            }
        }

        // Each Vision word goes to the run it overlaps most.
        for (li, line) in text.lines.enumerated() {
            for (wi, word) in line.words.enumerated() {
                let wb = box(word.box)
                var best: (Int, Int)?
                for r in runs.indices {
                    let b = runs[r].box
                    let ox = min(wb.x1, b.x1) - max(wb.x0, b.x0), oy = min(wb.y1, b.y1) - max(wb.y0, b.y0)
                    guard ox > 0, oy > 0 else { continue }
                    if best == nil || ox * oy > best!.1 { best = (r, ox * oy) }
                }
                if let (r, _) = best { runs[r].words.append(WordRef(line: li, word: wi)) }
            }
        }
        for r in runs.indices {
            runs[r].words.sort { (text.lines[$0.line].words[$0.word].box.topLeft.x) < (text.lines[$1.line].words[$1.word].box.topLeft.x) }
            let words = runs[r].words.map { text.lines[$0.line].words[$0.word] }
            runs[r].kind = classify(words: words, run: runs[r], pieces: pieces, isWord: isWord)
            // Ink without text at the paper's edge is a form number printed
            // sideways, a punch hole, or the edge itself, not a formula.
            if words.isEmpty, nearEdge(runs[r].box, width: width, height: pageHeight, resolution: text.resolution) {
                runs[r].kind = .plain
            }
        }
        return runs.sorted { ($0.box.y0, $0.box.x0) < ($1.box.y0, $1.box.x0) }
    }

    // MARK: Classification

    /// A token with its punctuation stripped.
    static func core(_ token: String) -> String {
        token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"'“”‘’()[]{}«»"))
    }

    /// An ordinary word: alphabetic Latin that `isWord` knows, or a long
    /// alphabetic token (technical terms; Vision's misreadings of formulas
    /// are short).
    public static func isOrdinary(_ token: String, isWord: (String) -> Bool) -> Bool {
        let word = core(token)
        guard !word.isEmpty, word.unicodeScalars.allSatisfy({ isLatinLetter($0) || $0 == "-" || $0 == "'" || $0 == "’" })
        else { return false }
        if word.count == 1 { return word == "a" }
        if functionNames.contains(word) { return false }
        if word.count >= 7 { return true }
        return word.split(separator: "-").allSatisfy { isWord($0.lowercased()) || isWord(String($0)) }
    }

    /// Names of functions are formulas, not words.
    static let functionNames: Set<String> = Set(("sin cos tan cot sec csc exp log ln min max det dim lim arg sup inf tr Tr sinh "
        + "cosh tanh arcsin arccos arctan mod gcd deg ker").split(separator: " ").map(String.init))

    /// Plain Latin text: Latin letters, digits, and ASCII punctuation.
    public static func isPlainLatin(_ token: String) -> Bool {
        token.unicodeScalars.allSatisfy { isLatinLetter($0) || ($0.isASCII && !$0.properties.isAlphabetic) }
    }

    static func isLatinLetter(_ s: Unicode.Scalar) -> Bool {
        guard s.properties.isAlphabetic else { return false }
        return s.value < 0x250 || (0x1E00...0x1EFF).contains(s.value)
    }

    /// A character of a script other than Latin, Greek, or the symbols.
    public static func isOtherScript(_ s: Unicode.Scalar) -> Bool {
        guard s.properties.isAlphabetic else { return false }
        return !(isLatinLetter(s) || (0x370...0x3FF).contains(s.value) || (0x1F00...0x1FFF).contains(s.value)
            || (0x2100...0x214F).contains(s.value) || (0x1D400...0x1D7FF).contains(s.value))
    }

    /// A token that says nothing about a formula: digits and punctuation,
    /// as in a reference such as `[3, (14)]`.
    static func isPlainNumber(_ token: String) -> Bool {
        !token.isEmpty && token.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) || ".,;:()[]-–§".unicodeScalars.contains($0) }
    }

    static func isSuspect(_ token: String, isWord: (String) -> Bool) -> Bool {
        if isOrdinary(token, isWord: isWord) || isPlainNumber(token) { return false }
        if token.unicodeScalars.contains(where: isOtherScript) { return true }
        let word = core(token)
        if word.count == 1 { return true }
        let letters = word.unicodeScalars.contains { $0.properties.isAlphabetic }
        let others = word.unicodeScalars.contains { !$0.properties.isAlphabetic }
        if letters && others { return true }
        return word.count <= 4
    }

    /// Ink this close to the paper's edge, without text, is not read.
    static let edgeMillimeters = 6.0

    static func nearEdge(_ b: Box, width: Int, height: Int, resolution: Int) -> Bool {
        let margin = Int((edgeMillimeters / 25.4 * Double(resolution)).rounded())
        return b.x0 < margin || b.y0 < margin || b.x1 > width - margin || b.y1 > height - margin
    }

    static func classify(words: [TextWord], run: Run, pieces: [Piece], isWord: (String) -> Bool) -> Kind {
        let tokens = words.map(\.text)
        // A single stroke far wider than tall is a rule, whatever its
        // height (the run's line height is the stroke's own when nothing
        // else is on its line).
        if run.pieces.count == 1, let p = run.pieces.first.map({ pieces[$0] }), p.width >= 8 * p.height {
            return .plain
        }
        // A rule of a table, with whatever touches it, is not text.
        if tokens.isEmpty, run.pieces.contains(where: {
            pieces[$0].width >= 4 * run.lineHeight && 2 * pieces[$0].height <= run.lineHeight
        }) {
            return .plain
        }
        let ordinary = tokens.filter { isOrdinary($0, isWord: isWord) }
        // A formula misread as a word or two ("on (T)") is still a formula:
        // prose has more words than that, and more words than other tokens.
        if ordinary.count <= 2, 2 * ordinary.count <= tokens.count {
            // References and numbers alone are left as Vision read them.
            if !tokens.isEmpty, tokens.allSatisfy(isPlainNumber) { return .plain }
            return .formula
        }
        if tokens.contains(where: { isSuspect($0, isWord: isWord) }) { return .mixed }
        // Ink that no word covers.
        let boxes = words.map { box($0.box) }
        for i in run.pieces {
            let p = pieces[i]
            guard Double(p.height) >= 0.35 * Double(run.lineHeight) else { continue }
            let cx = (p.x0 + p.x1) / 2
            if !boxes.contains(where: { cx >= $0.x0 && cx <= $0.x1 }) { return .mixed }
        }
        return .plain
    }
}
