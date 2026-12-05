// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapImaging
import ScanSnapMac

/// A 300 dpi gray page with `lines` drawn in 28 pt Helvetica, each starting
/// one inch from the left and 0.6 inch below the previous; returns the page
/// and the drawn bounds of each line, in pixels from the top left.
private func rendered(_ lines: [String], width: Int = 2550, height: Int = 1200) -> (RasterPage, [CGRect]) {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let font = CTFontCreateWithName("Helvetica" as CFString, 28 * 300 / 72, nil)
    var bounds: [CGRect] = []
    for (index, text) in lines.enumerated() {
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        let baseline = Double(height) - 300 - Double(index) * 180
        context.textPosition = CGPoint(x: 300, y: baseline)
        // Before drawing, which moves the text position to the line's end.
        let ink = CTLineGetImageBounds(line, context)
        CTLineDraw(line, context)
        bounds.append(CGRect(x: ink.minX, y: Double(height) - ink.maxY, width: ink.width, height: ink.height))
    }
    let data = context.data!.assumingMemoryBound(to: UInt8.self)
    let pixels = Array(UnsafeBufferPointer(start: data, count: width * height))
    return (RasterPage(kind: .gray, width: width, height: height, resolution: 300, pixels: pixels), bounds)
}

/// Vision's accurate text recognition fails on GitHub's macOS runners
/// (CRImageReaderError 9, likely the model not loading in a virtual
/// machine); the CI workflow sets SCANSNAP_SKIP_VISION=1.
@Suite(.disabled(if: ProcessInfo.processInfo.environment["SCANSNAP_SKIP_VISION"] == "1",
                 "Vision text recognition is not available here"))
struct VisionRecognition {
    @Test func wordsComeBackWithTheirBoxes() throws {
        let (page, drawn) = rendered(["QUARTZ SPHINX 2026", "Jackdaws love my big sphinx"])
        let text = try VisionTextRecognizer().recognize(page, languages: ["en-US"])
        #expect(text.width == page.width && text.height == page.height && text.resolution == 300)
        #expect(text.lines.map(\.text) == ["QUARTZ SPHINX 2026", "Jackdaws love my big sphinx"])
        for (line, ink) in zip(text.lines, drawn) {
            #expect(line.words.map(\.text) == line.text.split(separator: " ").map(String.init))
            // The words run from the line's first ink to its last, in order,
            // and the line's ink sits inside the words' height.
            let first = try #require(line.words.first?.box), last = try #require(line.words.last?.box)
            #expect(abs(first.bottomLeft.x - ink.minX) < 15 && abs(last.bottomRight.x - ink.maxX) < 15)
            for word in line.words {
                #expect(abs(word.box.angle) < 0.01)
                #expect(word.box.topLeft.y <= ink.minY + 5 && word.box.bottomLeft.y >= ink.maxY - 5, "\(word.text)")
                #expect(word.box.height < 2 * ink.height, "\(word.text)")
            }
            let lefts = line.words.map(\.box.bottomLeft.x)
            #expect(lefts == lefts.sorted())
        }
    }

    @Test func blackAndWhitePagesAreRead() throws {
        let (gray, _) = rendered(["QUARTZ SPHINX"])
        let mono = gray.binarized(.fixed, threshold: 128)
        #expect(mono.kind == .mono)
        let text = try VisionTextRecognizer().recognize(mono, languages: nil)
        #expect(text.lines.map(\.text) == ["QUARTZ SPHINX"])
    }
}

/// Recognizes every page as one word, and counts the pages.
private final class StandInRecognizer: TextRecognizer, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }

    func recognize(_ page: RasterPage, languages: [String]?) throws -> PageText {
        lock.withLock { count += 1 }
        let box = TextQuad(x: 100, y: 100, width: Double(page.width) / 2, height: 40)
        return PageText(width: page.width, height: page.height, resolution: page.resolution, source: "stand-in",
                        lines: [TextLine(text: "Quartz", confidence: 1, box: box, words: [TextWord(text: "Quartz", box: box)])])
    }
}

/// Fails on every page.
private struct FailingRecognizer: TextRecognizer {
    struct Failure: Error {}
    func recognize(_ page: RasterPage, languages: [String]?) throws -> PageText { throw Failure() }
}

/// A 100 dpi letter frame on the backing, with bars unless `blank`.
private func frame(blank: Bool) -> RasterPage {
    let width = 900, height = 1250
    var pixels = [UInt8](repeating: 180, count: width * height)
    for y in 58..<1162 {
        for x in 23..<877 {
            let onSheet = y >= 60 && y < 1160 && x >= 25 && x < 875
            pixels[y * width + x] = onSheet ? 230 : 110
            if onSheet && !blank && y > 300 && y < 700 && x > 100 && x < 700 && y % 30 < 8 { pixels[y * width + x] = 40 }
        }
    }
    return RasterPage(kind: .gray, width: width, height: height, resolution: 100, pixels: pixels)
}

@Suite struct RecognitionInTheBackground {
    private func settings(_ values: [String: TOMLValue]) throws -> Settings {
        try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]),
                                     overrides: values.map { Override(path: $0.key, value: $0.value, option: "--set") }).settings
    }

    /// Two duplex sheets, by default with the back of the first blank:
    /// returns the folder, the queue, its pages, and the recognizer.
    private func process(_ settings: Settings, blank: (Int, Side) -> Bool = { $0 == 1 && $1 == .back }) async throws
        -> (URL, ProcessingQueue, [ProcessingQueue.Entry], StandInRecognizer) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "scansnap-text-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var page = settings.page
        page.rotate = .degrees(0)
        page.rotateBack = .degrees(0)
        let recognizer = StandInRecognizer()
        let queue = ProcessingQueue(processor: PageProcessor(page: page, calibration: .none, orientation: nil), folder: folder,
                                    console: Console(level: .quiet, sink: Capture()),
                                    recognition: ProcessingQueue.Recognition(recognizer: recognizer, settings: settings.ocr))
        for sheet in 1...2 {
            var pages: [(side: Side, file: URL, resolution: Int)] = []
            for side in [Side.front, .back] {
                let file = folder.appending(path: SessionFolder.fileName(sheet: sheet, side: side))
                try ProcessingQueue.writePPM(frame(blank: blank(sheet, side)), to: file)
                pages.append((side, file, 100))
            }
            queue.submit(sheet: sheet, pages: pages)
        }
        let entries = await queue.finish(order: .normal, blank: .drop, sides: .duplex)
        return (folder, queue, entries, recognizer)
    }

    @Test func onlyTheFirstPagesGetTextWhenAsked() async throws {
        let (folder, queue, entries, recognizer) = try await process(try settings(["ocr.pages": .integer(1)]))
        defer { try? FileManager.default.removeItem(at: folder) }
        let texts = await queue.texts(for: entries)
        #expect(texts.map { $0 != nil } == [true, false, false])
        // The second sheet was not recognized at all.
        #expect(recognizer.calls == 1)
    }

    /// A blank sheet before the first page with ink is left out, so the
    /// first page of the document comes from the second sheet.
    @Test func aBlankFirstSheetDoesNotUseUpThePagesWithText() async throws {
        let (folder, queue, entries, recognizer) = try await process(try settings(["ocr.pages": .integer(1)]),
                                                                     blank: { sheet, _ in sheet == 1 })
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(entries.map(\.sheet) == [2, 2])
        let texts = await queue.texts(for: entries)
        #expect(texts.map { $0 != nil } == [true, false])
        // Both sides of the second sheet: its back could have come first.
        #expect(recognizer.calls == 2)
    }

    @Test func keptPagesGetTextWhichTheSaveAddsAndTheSessionKeeps() async throws {
        let settings = try settings(["ocr.sidecar": .string("txt")])
        let (folder, queue, entries, recognizer) = try await process(settings)
        defer { try? FileManager.default.removeItem(at: folder) }
        let texts = await queue.texts(for: entries)
        #expect(entries.count == 3 && texts.allSatisfy { $0?.plainText == "Quartz" })
        // The blank page was not recognized.
        #expect(recognizer.calls == 3)
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "text").path).sorted()
        #expect(kept == ["sheet-001-front.json", "sheet-002-back.json", "sheet-002-front.json"])
        #expect(try PageText.read(folder.appending(path: "text/sheet-002-back.json")) == texts[2])

        let output = folder.appending(path: "out")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var finisher = Finisher(settings: settings, output: output.appending(path: "doc.pdf").path, formatIsFixed: false,
                                workingDirectory: output, encoder: ImageIOEncoder())
        finisher.recognition = ProcessingQueue.Recognition(recognizer: StandInRecognizer(), settings: settings.ocr)
        let stdout = Capture(), status = Capture()
        let pages = ScanSnapCommand.Pages(files: entries.map { ($0.file, $0.resolution) }, queue: queue, entries: entries)
        try await ScanSnapCommand.save(pages, folder: folder, typed: nil, scanDate: nil, finisher: finisher,
                                       console: Console(level: .normal, sink: status), stdout: stdout)
        // Only the document goes to stdout; the sidecar is reported.
        #expect(stdout.snapshot == output.appending(path: "doc.pdf").path + "\n")
        #expect(status.snapshot.contains("text in \(output.appending(path: "doc.txt").path)"))
        let raw = String(decoding: try Data(contentsOf: output.appending(path: "doc.pdf")), as: UTF8.self)
        #expect(raw.contains("/Font << /F0") && raw.contains("/Count 3"))
        #expect(try String(contentsOf: output.appending(path: "doc.txt"), encoding: .utf8) == "Quartz\n\u{0C}Quartz\n\u{0C}Quartz\n")
        // The processed pages go, the text stays with the session.
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "processed").path))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "text").path))
    }

    /// With `output.keep_raw = "never"`, the session folder goes after the
    /// save only when nothing is left to add from it.
    @Test(arguments: [false, true])
    func keepRawNeverKeepsTheFolderWhenTextIsMissing(fails: Bool) async throws {
        let settings = try settings(["output.keep_raw": .string("never")])
        let folder = FileManager.default.temporaryDirectory.appending(path: "scansnap-text-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recognition = ProcessingQueue.Recognition(recognizer: fails ? FailingRecognizer() : StandInRecognizer(),
                                                      settings: settings.ocr)
        let queue = ProcessingQueue(processor: PageProcessor(page: settings.page, calibration: .none, orientation: nil),
                                    folder: folder, console: Console(level: .quiet, sink: Capture()), recognition: recognition)
        let file = folder.appending(path: SessionFolder.fileName(sheet: 1, side: .front))
        try ProcessingQueue.writePPM(frame(blank: false), to: file)
        queue.submit(sheet: 1, pages: [(.front, file, 100)])
        let entries = await queue.finish(order: .normal, blank: .keep, sides: .front)

        let output = FileManager.default.temporaryDirectory.appending(path: "scansnap-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }
        var finisher = Finisher(settings: settings, output: output.appending(path: "doc.pdf").path, formatIsFixed: false,
                                workingDirectory: output, encoder: ImageIOEncoder())
        finisher.recognition = recognition
        let pages = ScanSnapCommand.Pages(files: entries.map { ($0.file, $0.resolution) }, queue: queue, entries: entries)
        try await ScanSnapCommand.save(pages, folder: folder, typed: nil, scanDate: nil, finisher: finisher,
                                       console: Console(level: .quiet, sink: Capture()), stdout: Capture())
        #expect(FileManager.default.fileExists(atPath: output.appending(path: "doc.pdf").path))
        #expect(FileManager.default.fileExists(atPath: folder.path) == fails)
    }

    @Test func outputOpenOpensTheFilesOnceTheTextIsIn() async throws {
        for open in [false, true] {
            let settings = try settings(["output.open": .bool(open)])
            let (folder, queue, entries, _) = try await process(settings)
            defer { try? FileManager.default.removeItem(at: folder) }
            let output = folder.appending(path: "out")
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            var finisher = Finisher(settings: settings, output: output.appending(path: "doc.pdf").path, formatIsFixed: false,
                                    workingDirectory: output, encoder: ImageIOEncoder())
            finisher.recognition = ProcessingQueue.Recognition(recognizer: StandInRecognizer(), settings: settings.ocr)
            let opened = Capture()
            finisher.opener = { urls in
                // The text layer is in when the file is opened.
                let raw = (try? Data(contentsOf: urls[0])).map { String(decoding: $0, as: UTF8.self) } ?? ""
                opened.write(urls.map(\.lastPathComponent).joined() + (raw.contains("/Font << /F0") ? " with text" : ""))
                return urls
            }
            let status = Capture()
            let pages = ScanSnapCommand.Pages(files: entries.map { ($0.file, $0.resolution) }, queue: queue, entries: entries)
            try await ScanSnapCommand.save(pages, folder: folder, typed: nil, scanDate: nil, finisher: finisher,
                                           console: Console(level: .normal, sink: status), stdout: Capture())
            #expect(opened.snapshot == (open ? "doc.pdf with text" : ""))
            // A file that could not be opened is reported.
            #expect(status.snapshot.contains("warning: cannot open") == open)
        }
    }
}

/// The image streams of a PDF, in file order.
private func imageStreams(_ data: Data) -> [Data] {
    var streams: [Data] = []
    var from = data.startIndex
    while let image = data.range(of: Data("/Subtype /Image".utf8), in: from..<data.endIndex),
          let start = data.range(of: Data(">>\nstream\n".utf8), in: image.upperBound..<data.endIndex),
          let end = data.range(of: Data("\nendstream".utf8), in: start.upperBound..<data.endIndex) {
        streams.append(data[start.upperBound..<end.lowerBound])
        from = end.upperBound
    }
    return streams
}

@Suite struct TextAfterTheSave {
    @Test func addingTheTextLeavesTheImagesAsTheyWere() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "scansnap-identity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A color, a gray, and a black and white page.
        let (gray, _) = rendered(["QUARTZ SPHINX"], width: 1200, height: 600)
        let color = RasterPage(kind: .rgb, width: gray.width, height: gray.height, resolution: 300,
                               pixels: gray.pixels.enumerated().flatMap { [$0.element, UInt8($0.offset % 251), $0.element / 2] })
        let mono = gray.binarized(.fixed, threshold: 128)
        var files: [(url: URL, resolution: Int)] = []
        for (index, page) in [color, gray, mono].enumerated() {
            let url = dir.appending(path: "page-\(index).ppm")
            try ProcessingQueue.writePPM(page, to: url)
            files.append((url, 300))
        }
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings
        let saver = Saver(settings: settings, encoder: ImageIOEncoder())
        let plan = OutputPlan(directory: dir, stem: "doc", format: .pdf, pageCount: 3, split: 0, counterDigits: 3)
        let saved = try saver.save(files, plan: plan, metadata: nil)
        let before = try Data(contentsOf: saved[0])
        let text = try StandInRecognizer().recognize(gray, languages: nil)
        _ = try saver.addText([text, text, text], pages: files, plan: plan, metadata: nil)
        let after = try Data(contentsOf: saved[0])
        #expect(String(decoding: after, as: UTF8.self).contains("/Font << /F0"))
        let streams = imageStreams(before)
        #expect(streams.count == 3)
        #expect(imageStreams(after) == streams)
    }

    @Test func anInterruptSaysHowToAddTheText() {
        let interrupt = ScanSnapCommand.TextInterrupt(files: [URL(filePath: "/tmp/my scan.pdf")], lock: NSLock(),
                                                      console: Console(level: .quiet, sink: Capture()))
        #expect(interrupt.message == "cancelled: /tmp/my scan.pdf is saved without the text layer; to add it: "
            + "scansnap --reprocess '/tmp/my scan.pdf' --set output.overwrite=true")
    }
}
