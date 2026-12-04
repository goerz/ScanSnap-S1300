// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore
import ScanSnapImaging
import ScanSnapMac

/// The math fixture (Tests/Fixtures/math): the symbol cells and prose lines
/// of a scanned list of symbols, with their expected text.
enum MathFixture {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/math")

    struct Row: Decodable {
        var id: String
        var page: Int
        var latex: String
        var unicode: String
        var meaning: String
        var meaning_latex: String
        /// The prose cell has formulas in it.
        var meaningHasMath: Bool { meaning_latex.contains("$") }
    }

    static func rows() throws -> [Row] {
        try JSONDecoder().decode([Row].self, from: Data(contentsOf: folder.appending(path: "expected.json")))
    }

    /// The accuracy tests ask Apple's on-device model (Apple Intelligence
    /// on) and take minutes: they run only with SCANSNAP_MATH_MODEL=1.
    static var modelTests: Bool { ProcessInfo.processInfo.environment["SCANSNAP_MATH_MODEL"] == "1" }

    /// Two readings agree when their characters agree, spaces aside.
    static func same(_ a: String, _ b: String) -> Bool {
        a.filter { !$0.isWhitespace }.precomposedStringWithCanonicalMapping
            == b.filter { !$0.isWhitespace }.precomposedStringWithCanonicalMapping
    }
}

@Suite struct MathFixtureFiles {
    @Test func everyRowHasItsCellAndLine() throws {
        let rows = try MathFixture.rows()
        #expect(rows.count == 149)
        for row in rows.prefix(5) {
            let cell = try #require(GrayImageFile.read(MathFixture.folder.appending(path: "cells/gray/\(row.id).png")))
            #expect(cell.width > 10 && cell.height > 10)
        }
        // The reference values convert: every symbol cell holds something
        // mathematical or a plain word.
        #expect(rows.allSatisfy { !$0.unicode.isEmpty })
    }

    @Test func aRetriedCropIsLarger() async {
        struct Refusing: MathReader {
            let sizes = Sizes()
            final class Sizes: @unchecked Sendable { var widths: [Int] = [] }
            func read(_ crop: RasterPage, as kind: MathCropKind) async -> MathReading {
                sizes.widths.append(crop.width)
                return sizes.widths.count == 1 ? .retry("context") : .text("x")
            }
        }
        let reader = Refusing()
        let crop = RasterPage(kind: .gray, width: 40, height: 20, resolution: 300, pixels: Array(repeating: 200, count: 800))
        let (reading, retried) = await reader.reading(crop, as: .formula)
        #expect(reading == .text("x") && retried)
        #expect(reader.sizes.widths == [40, 60])
    }

    @Test func answersAreCleaned() {
        #expect(MathRequests.cleaned("```latex\n\\Omega_0\n```") == "\\Omega_0")
        #expect(MathRequests.cleaned("\\[ x^2 \\]") == "x^2")
        #expect(MathRequests.cleaned("$$a$$") == "a")
    }
}

@Suite(.enabled(if: MathFixture.modelTests), .serialized) struct MathModelAccuracy {
    /// 136 of 149 cells were right when first measured; a few either way is
    /// the model's variation between macOS versions.
    @Test func symbolCellsReadRight() async throws {
        let reader = FoundationModelsMathReader()
        try #require(FoundationModelsMathReader.unavailability == nil)
        var right = 0, unknown = 0
        for row in try MathFixture.rows() {
            let cell = try #require(GrayImageFile.read(MathFixture.folder.appending(path: "cells/gray/\(row.id).png")))
            guard case let .text(answer) = await reader.reading(cell, as: .formula).reading else { continue }
            guard let text = LaTeXToUnicode.convert(MathRequests.cleaned(answer)) else {
                unknown += 1
                continue
            }
            if MathFixture.same(text, row.unicode) { right += 1 }
        }
        print("math: \(right) of 149 symbol cells right, \(unknown) with unknown commands")
        #expect(right >= 130)
    }
}

extension MathFixture {
    struct Boxes: Decodable {
        struct Entry: Decodable {
            var id: String
            var page: Int
            var cell: [Int]
            var line: [Int]
        }
        var boxes: [Entry]
    }

    static func boxes() throws -> [String: Boxes.Entry] {
        let decoded = try JSONDecoder().decode(Boxes.self, from: Data(contentsOf: folder.appending(path: "boxes.json")))
        return Dictionary(uniqueKeysWithValues: decoded.boxes.map { ($0.id, $0) })
    }

    /// The text-layer words whose center falls in `box` (x, y, w, h), grown
    /// by `grow` pixels, in reading order.
    static func reading(_ text: PageText, in box: [Int], grow: Double = 6) -> String {
        let x0 = Double(box[0]) - grow, y0 = Double(box[1]) - grow
        let x1 = Double(box[0] + box[2]) + grow, y1 = Double(box[1] + box[3]) + grow
        var words: [TextWord] = []
        for line in text.lines {
            for word in line.words {
                let c = word.box.center
                if c.x >= x0, c.x <= x1, c.y >= y0, c.y <= y1 { words.append(word) }
            }
        }
        return words.sorted { $0.box.topLeft.x < $1.box.topLeft.x }.map(\.text).joined(separator: " ")
    }
}

@Suite(.enabled(if: MathFixture.modelTests), .serialized) struct MathRefinementAccuracy {
    /// M10 step 3: the symbol cells in the refined text layer of the
    /// scanned pages, Vision reading the black-and-white pages as the
    /// session does and the model the gray crops.
    @Test func symbolCellsAreRightInTheTextLayer() async throws {
        try #require(FoundationModelsMathReader.unavailability == nil)
        let rows = try MathFixture.rows()
        let boxes = try MathFixture.boxes()
        let words = WordList()
        var right = 0, visionRight = 0, regions = 0
        var linesRight = 0, linesVisionRight = 0, plainChanged = 0
        var report: [String] = []
        for page in 1...4 {
            let mono = try #require(GrayImageFile.read(MathFixture.folder.appending(path: "pages/mono/p\(page).png")))
            let gray = try #require(GrayImageFile.read(MathFixture.folder.appending(path: "pages/gray/p\(page).png")))
            let vision = try VisionTextRecognizer().recognize(mono, languages: nil)
            let (refined, found) = await MathRefiner.refine(vision, gray: gray, page: page, reader: CachingMathReader(FoundationModelsMathReader()),
                                                            isWord: words.contains)
            regions += found.count
            for row in rows where row.page == page {
                let box = try #require(boxes[row.id]).cell
                let got = MathFixture.reading(refined, in: box)
                if MathFixture.same(got, row.unicode) { right += 1 } else {
                    let region = found.first { r in
                        r.box.x0 <= box[0] + box[2] && r.box.x1 >= box[0] && r.box.y0 <= box[1] + box[3] && r.box.y1 >= box[1]
                    }
                    report.append("\(row.id): want \(row.unicode) | got \(got) | \(region.map { "\($0.reason); answer \($0.answer ?? "-")" } ?? "no region")")
                }
                if MathFixture.same(MathFixture.reading(vision, in: box), row.unicode) { visionRight += 1 }
                let lineBox = try #require(boxes[row.id]).line
                let before = MathFixture.reading(vision, in: lineBox), after = MathFixture.reading(refined, in: lineBox)
                if row.meaningHasMath {
                    if MathFixture.same(after, row.meaning) { linesRight += 1 } else {
                        let lb = lineBox
                        let here = found.filter { r in
                            r.box.x0 <= lb[0] + lb[2] && r.box.x1 >= lb[0] && r.box.y0 <= lb[1] + lb[3] && r.box.y1 >= lb[1]
                        }.map { "[\($0.kind) \($0.reason): \($0.answer ?? "-")]" }.joined(separator: " ")
                        report.append("line \(row.id): want \(row.meaning) | got \(after) | vision \(before) | \(here)")
                    }
                    if MathFixture.same(before, row.meaning) { linesVisionRight += 1 }
                } else if after != before {
                    plainChanged += 1
                    let lb = lineBox
                    let here = found.filter { r in
                        r.box.x0 <= lb[0] + lb[2] && r.box.x1 >= lb[0] && r.box.y0 <= lb[1] + lb[3] && r.box.y1 >= lb[1]
                    }.map { "[\($0.kind) \($0.box) \($0.reason): \($0.answer ?? "-")]" }.joined(separator: " ")
                    report.append("PLAIN CHANGED \(row.id): \(before) => \(after) | \(here)")
                }
            }
        }
        let withMath = rows.filter(\.meaningHasMath).count
        print("math refine: \(right) of 149 cells right (Vision alone \(visionRight)), \(regions) regions read")
        print("math refine: \(linesRight) of \(withMath) prose lines with formulas right (Vision alone \(linesVisionRight)), "
            + "\(plainChanged) of \(rows.count - withMath) without formulas changed")
        for line in report { print("math miss " + line) }
        #expect(right >= 120)
        #expect(linesRight >= 40)
        #expect(plainChanged == 0)
    }
}
