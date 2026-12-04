// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreText
import Foundation
import PDFKit
import Testing
@testable import ScanSnapCore

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-text-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A line of words on a 300 dpi page, each `width` px wide with `gap` px
/// between them, `height` px high, its baseline at `baseline`.
private func line(_ words: [String], x: Double = 150, baseline: Double, width: Double = 200, gap: Double = 50,
                  height: Double = 60) -> TextLine {
    var boxes: [TextWord] = []
    var left = x
    for word in words {
        boxes.append(TextWord(text: word, box: TextQuad(x: left, y: baseline - height, width: width, height: height)))
        left += width + gap
    }
    return TextLine(text: words.joined(separator: " "), confidence: 1,
                    box: TextQuad(x: x, y: baseline - height, width: left - gap - x, height: height), words: boxes)
}

/// A letter page at 300 dpi with two lines.
private let letter = PageText(width: 2550, height: 3300, resolution: 300, source: "test", lines: [
    line(["Quartz", "sphinx", "judge"], baseline: 400),
    line(["Größe", "Ω≤1"], baseline: 600),
])

/// The text matrices of a content stream, with the codes they show.
private func shows(_ content: String) -> [(matrix: [Double], codes: String)] {
    let lines = content.split(separator: "\n")
    return lines.indices.compactMap { i -> ([Double], String)? in
        guard lines[i].hasSuffix(" Tm"), i + 1 < lines.count else { return nil }
        let matrix = lines[i].split(separator: " ").dropLast().compactMap { Double($0) }
        let codes = lines[i + 1].dropFirst().prefix { $0 != ">" }
        return (matrix, String(codes))
    }
}

/// A blank gray page of `text`'s size, written with its text layer.
private func pdf(_ text: PageText, to url: URL) throws {
    let writer = try PDFWriter(url: url)
    let image = PDFImage(width: 1, height: 1, gray: true, bitsPerComponent: 8, filter: .flate, data: Zlib.compress([255]))
    try writer.addPage(image, widthPoints: Double(text.width) * 72 / Double(text.resolution),
                       heightPoints: Double(text.height) * 72 / Double(text.resolution), text: text)
    try writer.finish(metadata: nil)
}

@Suite struct TextLayers {
    @Test func eachWordStartsOnItsBoxAndIsStretchedToItsLength() throws {
        let content = TextLayer.content(letter, widthPoints: 612, heightPoints: 792)
        #expect(content.hasPrefix("BT\n3 Tr\n/F0 1 Tf\n"))
        let all = shows(content)
        // Words and the spaces between them, line by line.
        func hex(_ text: String) -> String { text.utf16.map { String(format: "%04X", $0) }.joined() }
        #expect(all.map(\.codes) == ["Quartz", " ", "sphinx", " ", "judge", "Größe", " ", "Ω≤1"].map(hex))
        // "Quartz": 6 advances of 0.5 fill 200 px = 48 pt; one unit up is
        // the line's 60 px = 14.4 pt; it starts at 150 px = 36 pt, on the
        // baseline 400 px = 96 pt from the top.
        let quartz = all[0].matrix
        #expect(abs(quartz[0] - 48 / 3) < 1e-3 && abs(quartz[1]) < 1e-9)
        #expect(abs(quartz[2]) < 1e-9 && abs(quartz[3] - 14.4) < 1e-3)
        #expect(abs(quartz[4] - 36) < 1e-3 && abs(quartz[5] - (792 - 96)) < 1e-3)
        // The space spans the 50 px gap after it.
        let space = all[1].matrix
        #expect(abs(space[4] - 84) < 1e-3 && abs(space[0] - 12 / 0.5) < 1e-3)
        // Characters outside the Basic Multilingual Plane become U+FFFD.
        #expect(TextLayer.utf16("a😀") == [0x61, 0xFFFD])
    }

    @Test func aTurnedLineKeepsItsDirection() throws {
        // A line running up the page (text turned a quarter counterclockwise):
        // left at the bottom, top towards the left edge.
        let word = TextWord(text: "up", box: TextQuad(topLeft: TextPoint(100, 1000), topRight: TextPoint(100, 800),
                                                      bottomRight: TextPoint(160, 800), bottomLeft: TextPoint(160, 1000)))
        let text = PageText(width: 1000, height: 1200, resolution: 300, source: "test",
                            lines: [TextLine(text: "up", confidence: 1, box: word.box, words: [word])])
        let matrix = try #require(shows(TextLayer.content(text, widthPoints: 240, heightPoints: 288)).first?.matrix)
        // Along: 200 px = 48 pt upwards over 2 advances of 0.5; up: 60 px =
        // 14.4 pt to the left; origin 160 px, 1000 px from the top.
        #expect(abs(matrix[0]) < 1e-9 && abs(matrix[1] - 48) < 1e-3)
        #expect(abs(matrix[2] + 14.4) < 1e-3 && abs(matrix[3]) < 1e-9)
        #expect(abs(matrix[4] - 38.4) < 1e-3 && abs(matrix[5] - (288 - 240)) < 1e-3)
    }

    @Test func theFontProgramIsAValidTrueTypeFont() throws {
        let font = TextLayer.fontProgram
        // The whole font sums to the magic number, and so does each table
        // to its directory entry.
        #expect(TextLayer.checksum(font) == 0xB1B0_AFBA)
        let count = Int(font[4]) << 8 | Int(font[5])
        var tags: [String] = []
        for k in 0..<count {
            let entry = Array(font[12 + 16 * k..<12 + 16 * (k + 1)])
            func u32(_ i: Int) -> Int { entry[i..<i + 4].reduce(0) { $0 << 8 | Int($1) } }
            let tag = String(decoding: entry[0..<4], as: UTF8.self)
            tags.append(tag)
            if tag != "head" { #expect(Int(TextLayer.checksum(Array(font[u32(8)..<u32(8) + u32(12)]))) == u32(4)) }
        }
        #expect(tags == tags.sorted())
        let descriptor = try #require(CTFontManagerCreateFontDescriptorFromData(Data(font) as CFData))
        let ctFont = CTFontCreateWithFontDescriptor(descriptor, 1000, nil)
        #expect(CTFontGetGlyphCount(ctFont) == 2)
        // The glyph encloses nothing, but its bounds span its box.
        var glyph: CGGlyph = 1
        let bounds = CTFontGetBoundingRectsForGlyphs(ctFont, .horizontal, &glyph, nil, 1)
        #expect(abs(bounds.width - 500) < 1 && abs(bounds.height - 1000) < 1)
        let path = try #require(CTFontCreatePathForGlyph(ctFont, glyph, nil))
        #expect(path.boundingBoxOfPath.width * path.boundingBoxOfPath.height > 0)
        #expect(!path.contains(CGPoint(x: 100, y: 900)) && !path.contains(CGPoint(x: 400, y: 100)))
    }

    @Test func readersFindEachWordOnItsBox() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "text.pdf")
        try pdf(letter, to: url)
        let document = try #require(PDFDocument(url: url))
        let page = try #require(document.page(at: 0))
        let string = try #require(page.string)
        #expect(string.contains("Quartz sphinx judge"))
        #expect(string.contains("Größe Ω≤1"))
        for line in letter.lines {
            for word in line.words {
                let hit = try #require(document.findString(word.text, withOptions: []).first)
                let bounds = hit.bounds(for: page)
                // In points, y up.
                let box = CGRect(x: word.box.bottomLeft.x * 0.24, y: 792 - word.box.bottomLeft.y * 0.24,
                                 width: word.box.length * 0.24, height: word.box.height * 0.24)
                #expect(abs(bounds.minX - box.minX) < 0.5 && abs(bounds.maxX - box.maxX) < 0.5, "\(word.text)")
                #expect(abs(bounds.minY - box.minY) < 0.5 && abs(bounds.maxY - box.maxY) < 0.5, "\(word.text)")
            }
        }
        // One font, written once, with the page's text drawn invisibly.
        let raw = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(raw.components(separatedBy: "/Subtype /Type0").count == 2)
        #expect(raw.contains("/FontFile2") && raw.contains("/ToUnicode"))
    }

    @Test func aPageWithoutTextHasNoFont() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "empty.pdf")
        try pdf(PageText(width: 2550, height: 3300, resolution: 300, source: "test", lines: []), to: url)
        let raw = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(!raw.contains("/Font"))
    }

    @Test func theTextSurvivesJSON() throws {
        let back = try JSONDecoder().decode(PageText.self, from: try letter.json())
        #expect(back == letter)
    }
}

@Suite struct Sidecars {
    @Test func plainTextHasALinePerLineAndAFormFeedPerPage() {
        #expect(TextSidecar.plain([letter, nil, letter]) == "Quartz sphinx judge\nGröße Ω≤1\n\u{0C}\n\u{0C}Quartz sphinx judge\nGröße Ω≤1\n")
    }

    @Test func markdownJoinsCloseLinesIntoParagraphs() {
        let text = PageText(width: 2550, height: 3300, resolution: 300, source: "test", lines: [
            line(["# 1. Not", "a heading"], baseline: 400),
            line(["still", "*the* same"], baseline: 470),
            line(["new", "paragraph"], baseline: 700),
            line(["far", "right"], x: 1500, baseline: 770),
        ])
        #expect(TextSidecar.markdown([text]) == """
            <!-- page 1 -->

            \\# 1. Not a heading still \\*the\\* same

            new paragraph

            far right

            """)
        #expect(TextSidecar.escaped("12. May") == "12\\. May")
        #expect(TextSidecar.escaped("- item") == "\\- item")
    }
}

@Suite struct SavingText {
    private func settings(_ sidecar: String) throws -> Settings {
        try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]),
                                     overrides: [Override(path: "ocr.sidecar", value: .string(sidecar), option: "--set")]).settings
    }

    private struct Encoder: ImageEncoder {
        func jpeg(_ page: RasterPage, quality: Int) throws(EncodeError) -> Data { Data("JPEG".utf8) }
        func write(_ pages: [RasterPage], to url: URL, format: Settings.Format, options: ImageFileOptions) throws(EncodeError) {
            guard (try? Data("IMAGE".utf8).write(to: url)) != nil else { throw EncodeError("cannot write") }
        }
    }

    @Test func theTextReplacesThePDFAndGoesToTheSidecar() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = dir.appending(path: "raw.ppm")
        var data = Data("P5\n2550 3300\n255\n".utf8)
        data.append(contentsOf: [UInt8](repeating: 255, count: 2550 * 3300))
        try data.write(to: page)
        let saver = Saver(settings: try settings("txt"), encoder: Encoder())
        let plan = OutputPlan(directory: dir, stem: "doc", format: .pdf, pageCount: 2, split: 0, counterDigits: 3)
        let files = try saver.save([(page, 300), (page, 300)], plan: plan, metadata: nil, session: "2026-12-03-120000")
        #expect(!String(decoding: try Data(contentsOf: files[0]), as: UTF8.self).contains("/Font"))
        let sidecars = try saver.addText([nil, letter], pages: [(page, 300), (page, 300)], plan: plan, metadata: nil,
                                         session: "2026-12-03-120000")
        let raw = String(decoding: try Data(contentsOf: files[0]), as: UTF8.self)
        #expect(raw.contains("/Font << /F0") && raw.contains("/Count 2"))
        #expect(PDFWriter.session(of: files[0]) == "2026-12-03-120000")
        #expect(sidecars.sidecars.map(\.lastPathComponent) == ["doc.txt"])
        #expect(try String(contentsOf: sidecars.sidecars[0], encoding: .utf8) == "\n\u{0C}Quartz sphinx judge\nGröße Ω≤1\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }.isEmpty)
    }

    @Test func imageFilesGetOnlyTheSidecar() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = dir.appending(path: "raw.ppm")
        try Data("P5\n2 2\n255\n".utf8 + [255, 255, 255, 255]).write(to: page)
        let saver = Saver(settings: try settings("md"), encoder: Encoder())
        let plan = OutputPlan(directory: dir, stem: "doc", format: .png, pageCount: 1, split: 0, counterDigits: 3)
        let files = try saver.save([(page, 300)], plan: plan, metadata: nil)
        let sidecars = try saver.addText([letter], pages: [(page, 300)], plan: plan, metadata: nil)
        #expect(try String(contentsOf: files[0], encoding: .utf8) == "IMAGE")
        #expect(sidecars.sidecars.map(\.lastPathComponent) == ["doc.md"])
        // Without a sidecar, there is nothing to write for images.
        let none = try Saver(settings: try settings("off"), encoder: Encoder())
            .addText([letter], pages: [(page, 300)], plan: plan, metadata: nil)
        #expect(none.sidecars.isEmpty)
    }
}
