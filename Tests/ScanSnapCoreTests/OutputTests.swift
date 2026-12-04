// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

private func defaults(_ overrides: [String: TOMLValue] = [:]) throws -> Settings {
    let list = overrides.map { Override(path: $0.key, value: $0.value, option: "--set") }
    return try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: list).settings
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-output-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A JPEG "encoder" that marks its output, so tests see which path a page
/// took without ImageIO.
private struct FakeEncoder: ImageEncoder {
    func jpeg(_ page: RasterPage, quality: Int) throws(EncodeError) -> Data {
        Data("JPEG \(page.width)x\(page.height) q\(quality)".utf8)
    }

    func write(_ pages: [RasterPage], to url: URL, format: Settings.Format, options: ImageFileOptions) throws(EncodeError) {
        let text = pages.map { "\($0.kind.rawValue) \($0.width)x\($0.height)" }.joined(separator: "\n")
        guard (try? Data(text.utf8).write(to: url)) != nil else { throw EncodeError("cannot write") }
    }
}

private func writePPM(_ url: URL, width: Int, height: Int, value: (Int, Int) -> UInt8) throws {
    var data = Data("P6\n\(width) \(height)\n255\n".utf8)
    for y in 0..<height {
        for x in 0..<width {
            let v = value(x, y)
            data.append(contentsOf: [v, v, v])
        }
    }
    try data.write(to: url)
}

@Suite struct PDFFiles {
    @Test func structureAndOffsets() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "t.pdf")
        let writer = try PDFWriter(url: url)
        let image = PDFImage(width: 2, height: 1, gray: true, bitsPerComponent: 8, filter: .flate, data: Zlib.compress([0, 255]))
        try writer.addPage(image, widthPoints: 612, heightPoints: 792)
        try writer.addPage(image, widthPoints: 622.08, heightPoints: 841.68)
        try writer.finish(metadata: PDFMetadata(title: "Brief für Anna", keywords: ["Invoice"], created: Date(timeIntervalSince1970: 0)))
        let data = try Data(contentsOf: url)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasPrefix("%PDF-1.4\n"))
        #expect(text.contains("/MediaBox [0 0 612 792]"))
        #expect(text.contains("/MediaBox [0 0 622.08 841.68]"))
        #expect(text.contains("/Count 2"))
        #expect(text.contains("/Keywords (Invoice)"))
        #expect(text.contains("/Title <FEFF"))
        #expect(text.hasSuffix("%%EOF\n"))

        // Every xref entry points at its object.
        let startxref = try #require(text.range(of: "startxref\n", options: .backwards))
        let xrefOffset = try #require(Int(text[startxref.upperBound...].prefix { $0.isNumber }))
        let table = String(decoding: data[xrefOffset...], as: UTF8.self)
        let lines = table.split(separator: "\n")
        #expect(lines[0] == "xref")
        let count = try #require(Int(lines[1].split(separator: " ")[1]))
        for number in 1..<count {
            let entry = lines[2 + number]
            #expect(entry.count == 19) // 20 bytes with the newline
            let offset = try #require(Int(entry.prefix(10)))
            #expect(String(decoding: data[offset..<offset + 12], as: UTF8.self).hasPrefix("\(number) 0 obj"))
        }
    }

    @Test func numbersStringsAndDates() {
        #expect(PDFWriter.number(612) == "612")
        #expect(PDFWriter.number(622.08) == "622.08")
        #expect(PDFWriter.number(0.123456) == "0.1235")
        #expect(PDFWriter.textString("a (b) \\c") == "(a \\(b\\) \\\\c)")
        #expect(PDFWriter.textString("é") == "<FEFF00E9>")
        let date = ISO8601DateFormatter().date(from: "2026-12-03T13:28:03Z")!
        #expect(PDFWriter.date(date, timeZone: TimeZone(identifier: "America/New_York")!) == "D:20261203082803-05'00'")
    }

    @Test func zlibRoundTrip() throws {
        #expect(Zlib.adler32(Array("Wikipedia".utf8)) == 0x11e6_0398)
        let input = (0..<100_000).map { UInt8(truncatingIfNeeded: $0 * 7 / 3) }
        let stream = Zlib.compress(input)
        #expect(stream.prefix(2) == Data([0x78, 0x9c]))
        let body = stream.dropFirst(2).dropLast(4)
        let inflated = try (Data(body) as NSData).decompressed(using: .zlib) as Data
        #expect([UInt8](inflated) == input)
        let sum = Zlib.adler32(input)
        #expect(Array(stream.suffix(4)) == [UInt8(sum >> 24), UInt8(sum >> 16 & 0xff), UInt8(sum >> 8 & 0xff), UInt8(sum & 0xff)])
    }
}

@Suite struct Pages {
    @Test func grayAndMono() {
        let rgb = RasterPage(kind: .rgb, width: 9, height: 1, resolution: 300,
                             pixels: (0..<9).flatMap { x -> [UInt8] in x == 3 ? [0, 0, 0] : [255, 255, 255] })
        let gray = rgb.toGray()
        #expect(gray.kind == .gray && gray.pixels[3] == 0 && gray.pixels[0] == 255)
        let mono = rgb.toMono(threshold: 128)
        #expect(mono.bytesPerRow == 2)
        #expect(mono.pixels == [0b1110_1111, 0b1000_0000])
        #expect(mono.expandedToGray().pixels == gray.pixels)
    }

    @Test func sizeInPoints() {
        let page = RasterPage(kind: .gray, width: 2550, height: 3300, resolution: 300,
                              pixels: [UInt8](repeating: 0, count: 2550 * 3300))
        #expect(page.widthPoints == 612 && page.heightPoints == 792)
    }

    @Test func readsThePPMsTheSessionWrites() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "p.ppm")
        try writePPM(url, width: 3, height: 2) { x, y in UInt8(x + 10 * y) }
        let page = try RasterPage.readPPM(url, resolution: 150)
        #expect(page.width == 3 && page.height == 2 && page.resolution == 150)
        #expect(page.pixels[3 * 4] == 11)
        try Data("P6\n3 2\n255\n".utf8).write(to: url)
        #expect(throws: RasterPage.ReadError.self) { try RasterPage.readPPM(url, resolution: 150) }
    }
}

@Suite struct Names {
    let scanDate = ISO8601DateFormatter().date(from: "2026-12-03T17:08:03Z")!
    let utc = TimeZone(identifier: "UTC")!

    @Test func fallbackWhenAFieldIsUnknown() throws {
        let builder = NameBuilder(settings: try defaults().name, timeZone: utc)
        let fields = NameFields(scanDate: scanDate, pages: 3, profile: "default")
        let (name, template) = builder.name(fields)
        #expect(name == "2026-12-03-17-08-03")
        #expect(template.source == "{scan_date}-{scan_time}")
        var withTitle = fields
        withTitle.title = "Request for Information: Tax / 2026"
        #expect(builder.name(withTitle).name == "2026-12-03_Request_for_Information_Tax_2026")
    }

    @Test func extractedFieldsAreTrimmedAndTransliterated() throws {
        let builder = NameBuilder(settings: try defaults(["name.max_words": .integer(3)]).name, timeZone: utc)
        #expect(builder.words("Grüße aus Köln und mehr") == "Grusse_aus_Koln")
        #expect(builder.words("  ") == nil)
        let unicode = NameBuilder(settings: try defaults(["name.ascii": .bool(false), "name.separator": .string("-")]).name)
        #expect(unicode.words("Grüße aus Köln") == "Grüße-aus-Köln")
    }

    @Test func templateFields() throws {
        let settings = try defaults(["name.template": .string("{profile}_{pages}p_{n}"), "name.counter_digits": .integer(2)])
        let builder = NameBuilder(settings: settings.name, timeZone: utc)
        let fields = NameFields(scanDate: scanDate, pages: 4, profile: "receipts")
        #expect(builder.name(fields).name == "receipts_4p_01")
        #expect(builder.name(fields, counter: 12).name == "receipts_4p_12")
    }

    @Test func unsafeCharactersAreRemoved() {
        #expect(NameBuilder.safeFileName("..a/b:c*d?. ", ascii: true) == "abcd")
    }
}

@Suite struct Plans {
    let dir = URL(filePath: "/tmp/out", directoryHint: .isDirectory)

    @Test func filesPerFormat() {
        let pdf = OutputPlan(directory: dir, stem: "doc", format: .pdf, pageCount: 5, split: 0, counterDigits: 3)
        #expect(pdf.files.map(\.url.lastPathComponent) == ["doc.pdf"])
        #expect(pdf.files[0].pages == 0..<5)
        let split = OutputPlan(directory: dir, stem: "doc", format: .pdf, pageCount: 5, split: 2, counterDigits: 3)
        #expect(split.files.map(\.url.lastPathComponent) == ["doc-001.pdf", "doc-002.pdf", "doc-003.pdf"])
        #expect(split.files.map(\.pages) == [0..<2, 2..<4, 4..<5])
        let jpeg = OutputPlan(directory: dir, stem: "photo", format: .jpeg, pageCount: 2, split: 0, counterDigits: 3)
        #expect(jpeg.files.map(\.url.lastPathComponent) == ["photo-001.jpg", "photo-002.jpg"])
        let single = OutputPlan(directory: dir, stem: "photo", format: .png, pageCount: 1, split: 0, counterDigits: 3)
        #expect(single.files.map(\.url.lastPathComponent) == ["photo.png"])
        let tiff = OutputPlan(directory: dir, stem: "t", format: .tiff, pageCount: 3, split: 1, counterDigits: 2)
        #expect(tiff.files.map(\.url.lastPathComponent) == ["t-01.tif", "t-02.tif", "t-03.tif"])
    }

    @Test func collisionsGetACounter() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = try defaults()
        let fields = NameFields(scanDate: Date(), pages: 1, profile: "default")
        let target = SaveTarget(directory: dir, stem: "letter", format: .pdf)
        #expect(target.plan(pageCount: 1, settings: settings, fields: fields).files[0].url.lastPathComponent == "letter.pdf")
        try Data().write(to: dir.appending(path: "letter.pdf"))
        try Data().write(to: dir.appending(path: "letter_002.pdf"))
        #expect(target.plan(pageCount: 1, settings: settings, fields: fields).files[0].url.lastPathComponent == "letter_003.pdf")
        let overwrite = try defaults(["output.overwrite": .bool(true)])
        #expect(target.plan(pageCount: 1, settings: overwrite, fields: fields).files[0].url.lastPathComponent == "letter.pdf")
    }

    @Test func aSidecarOfTheNameTakesACounterForEveryFile() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fields = NameFields(scanDate: Date(), pages: 1, profile: "default")
        let target = SaveTarget(directory: dir, stem: "doc", format: .pdf)
        try Data().write(to: dir.appending(path: "doc.txt"))
        let txt = try defaults(["ocr.sidecar": .string("txt")])
        #expect(target.plan(pageCount: 1, settings: txt, fields: fields).files[0].url.lastPathComponent == "doc_002.pdf")
        // Without the sidecar, or another kind of it, doc.txt is no collision.
        for other in [try defaults(), try defaults(["ocr.sidecar": .string("md")]),
                      try defaults(["ocr.sidecar": .string("txt"), "ocr.enabled": .bool(false)])] {
            #expect(target.plan(pageCount: 1, settings: other, fields: fields).files[0].url.lastPathComponent == "doc.pdf")
        }
    }

    @Test func aCounterInTheTemplateCountsUp() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = try defaults(["name.template": .string("photo_{n}"), "output.directory": .string(dir.path)])
        let fields = NameFields(scanDate: Date(), pages: 1, profile: "photos")
        let target = SaveTarget.proposed(fields, settings: settings, workingDirectory: dir)
        #expect(target.stem == "photo_001")
        try Data().write(to: dir.appending(path: "photo_001.pdf"))
        #expect(target.plan(pageCount: 1, settings: settings, fields: fields).files[0].url.lastPathComponent == "photo_002.pdf")
    }

    @Test func typedNames() {
        let cwd = URL(filePath: "/work", directoryHint: .isDirectory)
        let out = URL(filePath: "/scans", directoryHint: .isDirectory)
        let bare = SaveTarget.named("letter", bareNameDirectory: out, workingDirectory: cwd, format: .pdf, formatIsFixed: false)
        #expect(bare.directory.path == "/scans" && bare.stem == "letter" && bare.format == .pdf)
        let path = SaveTarget.named("sub/pic.png", bareNameDirectory: out, workingDirectory: cwd, format: .pdf, formatIsFixed: false)
        #expect(path.directory.path == "/work/sub" && path.stem == "pic" && path.format == .png)
    }
}

@Suite struct Saving {
    @Test func savesAPDFAndLeavesNoTemporaryFiles() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = dir.appending(path: "raw.ppm")
        try writePPM(page, width: 30, height: 20) { x, _ in x < 15 ? 40 : 230 }
        let settings = try defaults()
        let saver = Saver(settings: settings, encoder: FakeEncoder())
        let plan = OutputPlan(directory: dir, stem: "doc", format: .pdf, pageCount: 2, split: 0, counterDigits: 3)
        let files = try saver.save([(page, 300), (page, 300)], plan: plan, metadata: nil)
        #expect(files.map(\.lastPathComponent) == ["doc.pdf"])
        let text = String(decoding: try Data(contentsOf: files[0]), as: UTF8.self)
        #expect(text.contains("/Filter /DCTDecode"))
        #expect(text.contains("JPEG 30x20 q80"))
        #expect(text.contains("/MediaBox [0 0 7.2 4.8]"))
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }
        #expect(left.isEmpty)
        // An existing file is not overwritten.
        let error = #expect(throws: Saver.SaveError.self) { try saver.save([(page, 300), (page, 300)], plan: plan, metadata: nil) }
        #expect(error?.kind == .exists)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }.isEmpty)
    }

    @Test func monoPagesAreOneBit() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = dir.appending(path: "raw.ppm")
        try writePPM(page, width: 16, height: 2) { x, _ in x < 8 ? 0 : 255 }
        let saver = Saver(settings: try defaults(["image.mode": .string("mono")]), encoder: FakeEncoder())
        let plan = OutputPlan(directory: dir, stem: "m", format: .pdf, pageCount: 1, split: 0, counterDigits: 3)
        let files = try saver.save([(page, 300)], plan: plan, metadata: nil)
        let text = String(decoding: try Data(contentsOf: files[0]), as: UTF8.self)
        #expect(text.contains("/ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /CCITTFaxDecode"))
        #expect(text.contains("/DecodeParms << /K -1 /Columns 16 /Rows 2 /BlackIs1 false >>"))
        // output.pdf.mono_compression = "flate"
        let flate = Saver(settings: try defaults(["image.mode": .string("mono"), "output.pdf.mono_compression": .string("flate")]),
                          encoder: FakeEncoder())
        let other = OutputPlan(directory: dir, stem: "f", format: .pdf, pageCount: 1, split: 0, counterDigits: 3)
        let flateText = String(decoding: try Data(contentsOf: try flate.save([(page, 300)], plan: other, metadata: nil)[0]),
                               as: UTF8.self)
        #expect(flateText.contains("/ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /FlateDecode"))
        #expect(saver.prepare(try RasterPage.readPPM(page, resolution: 300)).pixels == [0x00, 0xff, 0x00, 0xff])
    }

    @Test func imageFormatsGoThroughTheEncoder() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = dir.appending(path: "raw.ppm")
        try writePPM(page, width: 4, height: 2) { _, _ in 200 }
        let saver = Saver(settings: try defaults(["image.mode": .string("gray")]), encoder: FakeEncoder())
        let plan = OutputPlan(directory: dir, stem: "p", format: .png, pageCount: 2, split: 0, counterDigits: 3)
        let files = try saver.save([(page, 300), (page, 300)], plan: plan, metadata: nil)
        #expect(files.map(\.lastPathComponent) == ["p-001.png", "p-002.png"])
        #expect(try String(contentsOf: files[1], encoding: .utf8) == "gray 4x2")
    }

    @Test func aMissingOutputDirectoryIsAnError() throws {
        let saver = Saver(settings: try defaults(), encoder: FakeEncoder())
        let plan = OutputPlan(directory: URL(filePath: "/nonexistent-scansnap"), stem: "x", format: .pdf, pageCount: 1,
                              split: 0, counterDigits: 3)
        #expect(throws: Saver.SaveError.self) { try saver.save([(URL(filePath: "/dev/null"), 300)], plan: plan, metadata: nil) }
    }
}

@Suite struct SessionInFiles {
    @Test func aPDFNamesItsSessionWithOrWithoutMetadata() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = PDFImage(width: 2, height: 1, gray: true, bitsPerComponent: 8, filter: .flate, data: Zlib.compress([0, 255]))
        for metadata in [nil, PDFMetadata(title: "A (title)", keywords: [], created: nil)] {
            let url = dir.appending(path: "t.pdf")
            try? FileManager.default.removeItem(at: url)
            let writer = try PDFWriter(url: url)
            try writer.addPage(image, widthPoints: 612, heightPoints: 792)
            try writer.finish(metadata: metadata, session: "2026-12-03-132547")
            #expect(PDFWriter.session(of: url) == "2026-12-03-132547")
        }
        let plain = dir.appending(path: "plain.pdf")
        let writer = try PDFWriter(url: plain)
        try writer.addPage(image, widthPoints: 612, heightPoints: 792)
        try writer.finish(metadata: nil)
        #expect(PDFWriter.session(of: plain) == nil)
        try Data("not a PDF".utf8).write(to: dir.appending(path: "x.pdf"))
        #expect(PDFWriter.session(of: dir.appending(path: "x.pdf")) == nil)
    }

    @Test func sessionNamesAreFolderNames() {
        #expect(OutputSession.isValid("2026-12-03-132547"))
        #expect(OutputSession.isValid("2026-12-03-132547-2"))
        #expect(!OutputSession.isValid("../etc"))
        #expect(!OutputSession.isValid("a/b"))
        #expect(!OutputSession.isValid(""))
        #expect(!OutputSession.isValid(".hidden"))
    }
}
