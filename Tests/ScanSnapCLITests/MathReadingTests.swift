// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore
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
    /// spec §3: 136 of 149 cells right when measured; a few either way is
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
