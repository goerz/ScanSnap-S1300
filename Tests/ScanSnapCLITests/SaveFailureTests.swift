// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// How a save fails as the command sees it: the raw pages stay in the
// session folder, nothing is left under the final name or a temporary name,
// the outcome is a failure, and the message gives the way back.

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapImaging
import ScanSnapMac

/// A session folder with `sheets` duplex sheets of plain pages and an empty
/// output folder, both in `base`.
private struct Scratch {
    let base: URL
    let folder: URL
    let root: URL
    let config: URL
    let output: URL

    init(sheets: Int = 2) throws {
        base = FileManager.default.temporaryDirectory.appending(path: "scansnap-savefail-\(UUID().uuidString)")
        root = base.appending(path: "sessions")
        config = base.appending(path: "config")
        output = base.appending(path: "out")
        for url in [config, output] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let folder = try SessionFolder.create(root: root, settingsTOML: "")
        folder.describe(["resolution": .integer(150)])
        for number in 1...sheets {
            let pages: [(side: Side, page: PageBuffer)] = [Side.front, .back].map { side in
                let page = PageBuffer(width: 200, capacity: 150)
                page.height = 150
                for y in 0..<150 { let row = page.row(y); for i in 0..<(200 * 3) { row[i] = UInt8(200 + number * 10) } }
                return (side: side, page: page)
            }
            folder.add(ScannedSheet(number: number, pages: pages, linesRead: 150, linesReported: 150, blocks: 1, seconds: 0),
                       batch: 1, resolution: 150)
        }
        #expect(folder.waitUntilWritten().isEmpty)
        folder.unlock()
        self.folder = folder.url
    }

    func remove() {
        for url in [base, folder, output] { chmod(url.path, 0o755) }
        try? FileManager.default.removeItem(at: base)
    }

    var pages: ScanSnapCommand.Pages {
        get throws {
            ScanSnapCommand.Pages(files: try SessionRecord.read(folder).pages.map { (url: $0.file, resolution: $0.resolution) })
        }
    }

    /// The files of a folder and their bytes.
    func contents(_ url: URL) -> [String: Data] {
        // The run's log is appended to whatever happens.
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0 != SessionLog.fileName }
        return Dictionary(uniqueKeysWithValues: names.map { ($0, (try? Data(contentsOf: url.appending(path: $0))) ?? Data()) })
    }

    var outputNames: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: output.path)) ?? []).sorted() }

    func settings(_ values: [String: TOMLValue] = [:]) throws -> Settings {
        try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]),
                                     overrides: values.map { Override(path: $0.key, value: $0.value, option: "--set") }).settings
    }

    /// Saves to `output/name` (the positional `OUTPUT`).
    func finisher(_ settings: Settings, name: String = "doc.pdf", encoder: any ImageEncoder = ImageIOEncoder()) -> Finisher {
        Finisher(settings: settings, output: output.appending(path: name).path, formatIsFixed: false,
                 workingDirectory: output, encoder: encoder)
    }
}

/// ImageIO with a hook before each JPEG (numbered from 1) and before each
/// image file is written.
private final class HookedImageIO: ImageEncoder, @unchecked Sendable {
    private let base = ImageIOEncoder()
    private let lock = NSLock()
    private var count = 0
    let beforeJPEG: @Sendable (Int) throws(EncodeError) -> Void
    let beforeFile: @Sendable (URL) throws(EncodeError) -> Void

    init(beforeJPEG: @escaping @Sendable (Int) throws(EncodeError) -> Void = { _ in },
         beforeFile: @escaping @Sendable (URL) throws(EncodeError) -> Void = { _ in }) {
        self.beforeJPEG = beforeJPEG
        self.beforeFile = beforeFile
    }

    func jpeg(_ page: RasterPage, quality: Int) throws(EncodeError) -> Data {
        let number = lock.withLock {
            count += 1
            return count
        }
        try beforeJPEG(number)
        return try base.jpeg(page, quality: quality)
    }

    func write(_ pages: [RasterPage], to url: URL, format: Settings.Format, options: ImageFileOptions) throws(EncodeError) {
        try beforeFile(url)
        try base.write(pages, to: url, format: format, options: options)
    }

    func write(pageCount: Int, to url: URL, format: Settings.Format, options: ImageFileOptions,
               page: (Int) throws(EncodeError) -> RasterPage) throws(EncodeError) {
        try beforeFile(url)
        try base.write(pageCount: pageCount, to: url, format: format, options: options, page: page)
    }
}

/// Case 1: the destination goes, or turns read-only, after the session
/// started and before the save.
@Suite struct SavingToADestinationThatWent {
    @Test(arguments: ["removed", "read-only"])
    func keepsThePagesAndSaysHowToSaveThem(change: String) async throws {
        let s = try Scratch()
        defer { s.remove() }
        let finisher = s.finisher(try s.settings())
        let before = s.contents(s.folder)
        if change == "removed" {
            try FileManager.default.removeItem(at: s.output)
        } else {
            #expect(chmod(s.output.path, 0o555) == 0)
        }
        let stdout = Capture()
        let pages = try s.pages
        do throws(Saver.SaveError) {
            try await ScanSnapCommand.save(pages, folder: s.folder, typed: nil, scanDate: nil, finisher: finisher,
                                           console: Console(level: .quiet, sink: Capture()), stdout: stdout)
            Issue.record("the save cannot succeed")
        } catch {
            #expect(error.kind == .destination)
            let exit = ScanSnapCommand.failure(error, folder: s.folder)
            #expect(exit.status == .error)
            #expect(exit.message.hasPrefix(change == "removed" ? "the directory \(s.output.path) does not exist. "
                                                                : "\(s.output.path): cannot create "))
            #expect(exit.message.hasSuffix("The raw pages are in \(s.folder.path); to save them: scansnap --reprocess \(s.folder.path)"))
        }
        #expect(stdout.text.isEmpty)
        #expect(s.outputNames.isEmpty)
        #expect(s.contents(s.folder) == before, "the session folder is left as it was")
    }
}

/// Case 3: a file takes the proposed name before the save moves its own
/// there.
@Suite struct AFileThatTakesTheNameFirst {
    @Test func getsTheNextCounterAndKeepsItsBytes() throws {
        let s = try Scratch()
        defer { s.remove() }
        let theirs = s.output.appending(path: "doc.pdf")
        let encoder = HookedImageIO(beforeJPEG: { number in
            if number == 1 { try? Data("theirs".utf8).write(to: theirs) }
        })
        let saved = try s.finisher(try s.settings(), encoder: encoder).save(try s.pages.files, scanDate: Date(), typed: nil)
        #expect(saved.files.map(\.lastPathComponent) == ["doc_002.pdf"])
        #expect(try Data(contentsOf: theirs) == Data("theirs".utf8))
        #expect(s.outputNames == ["doc.pdf", "doc_002.pdf"])
    }

    @Test func isReplacedInOneStepWithOverwrite() throws {
        let s = try Scratch()
        defer { s.remove() }
        let theirs = s.output.appending(path: "doc.pdf")
        let encoder = HookedImageIO(beforeJPEG: { number in
            if number == 1 { try? Data("theirs".utf8).write(to: theirs) }
        })
        let settings = try s.settings(["output.overwrite": .bool(true)])
        let saved = try s.finisher(settings, encoder: encoder).save(try s.pages.files, scanDate: Date(), typed: nil)
        #expect(saved.files == [theirs])
        #expect(try Data(contentsOf: theirs).starts(with: Data("%PDF-".utf8)))
        #expect(s.outputNames == ["doc.pdf"])
    }
}

/// A 100 dpi frame of a letter sheet on the backing, with bars of "text".
private func frame() -> RasterPage {
    let width = 900, height = 1250
    var pixels = [UInt8](repeating: 180, count: width * height)
    for y in 58..<1162 {
        for x in 23..<877 {
            let onSheet = y >= 60 && y < 1160 && x >= 25 && x < 875
            pixels[y * width + x] = onSheet ? 230 : 110
            if onSheet && y > 300 && y < 700 && x > 100 && x < 700 && y % 30 < 8 { pixels[y * width + x] = 40 }
        }
    }
    return RasterPage(kind: .gray, width: width, height: height, resolution: 100, pixels: pixels)
}

/// Reads one word on every page.
private struct OneWord: TextRecognizer {
    func recognize(_ page: RasterPage, languages: [String]?) throws -> PageText {
        let box = TextQuad(x: 100, y: 100, width: Double(page.width) / 2, height: 40)
        return PageText(width: page.width, height: page.height, resolution: page.resolution, source: "test",
                        lines: [TextLine(text: "Quartz", confidence: 1, box: box, words: [TextWord(text: "Quartz", box: box)])])
    }
}

/// Runs `action` on the first write: the file is saved by then.
private final class TriggeringSink: TextSink, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    func write(_ text: String) {
        let first = lock.withLock {
            defer { buffer += text }
            return buffer.isEmpty
        }
        if first { action() }
    }
    var text: String { lock.withLock { buffer } }
}

/// Case 4: the text pass fails after the file is saved.
@Suite struct ATextPassThatFailsAfterTheSave {
    @Test func leavesTheSavedFileWithoutText() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "scansnap-savefail-text-\(UUID().uuidString)")
        let output = folder.appending(path: "out")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer {
            chmod(output.path, 0o755)
            try? FileManager.default.removeItem(at: folder)
        }
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings
        var page = settings.page
        page.rotate = .degrees(0)
        page.rotateBack = .degrees(0)
        let recognition = ProcessingQueue.Recognition(recognizer: OneWord(), settings: settings.ocr)
        let queue = ProcessingQueue(processor: PageProcessor(page: page, calibration: .none, orientation: nil), folder: folder,
                                    console: Console(level: .quiet, sink: Capture()), recognition: recognition)
        for sheet in 1...2 {
            let file = folder.appending(path: SessionFolder.fileName(sheet: sheet, side: .front))
            try ProcessingQueue.writePPM(frame(), to: file)
            queue.submit(sheet: sheet, pages: [(side: .front, file: file, resolution: 100)])
        }
        let entries = await queue.finish(order: .normal, blank: .keep, sides: .front)
        var finisher = Finisher(settings: settings, output: output.appending(path: "doc.pdf").path, formatIsFixed: false,
                                workingDirectory: output, encoder: ImageIOEncoder())
        finisher.recognition = recognition
        let pages = ScanSnapCommand.Pages(files: entries.map { ($0.file, $0.resolution) }, queue: queue, entries: entries)
        // The destination turns read-only once the file is saved.
        let stdout = TriggeringSink { chmod(output.path, 0o555) }
        let status = Capture()
        try await ScanSnapCommand.save(pages, folder: folder, typed: nil, scanDate: nil, finisher: finisher,
                                       console: Console(level: .normal, sink: status), stdout: stdout)
        let saved = output.appending(path: "doc.pdf")
        #expect(stdout.text == saved.path + "\n")
        #expect(status.text.contains("warning: \(output.path): cannot create "))
        #expect(status.text.contains("; the files have no text layer"))
        let raw = String(decoding: try Data(contentsOf: saved), as: UTF8.self)
        #expect(raw.contains("/Count 2") && !raw.contains("/Font << /F0"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path) == ["doc.pdf"])
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "sheet-001-front.ppm").path))
    }
}

/// Case 5: a save into several files that fails partway takes back the
/// files it moved, so the retry with a counter leaves one complete set.
@Suite struct ASaveIntoSeveralFilesThatFailsPartwayFirst {
    @Test func leavesOneCompleteSetAfterTheRetry() throws {
        let s = try Scratch()
        defer { s.remove() }
        let theirs = s.output.appending(path: "p-003.png")
        let encoder = HookedImageIO(beforeFile: { _ in
            if !FileManager.default.fileExists(atPath: theirs.path) { try? Data("theirs".utf8).write(to: theirs) }
        })
        let saved = try s.finisher(try s.settings(), name: "p.png", encoder: encoder).save(try s.pages.files, scanDate: Date(),
                                                                                         typed: nil)
        #expect(saved.files.map(\.lastPathComponent) == ["p_002-001.png", "p_002-002.png", "p_002-003.png", "p_002-004.png"])
        #expect(s.outputNames == ["p-003.png", "p_002-001.png", "p_002-002.png", "p_002-003.png", "p_002-004.png"])
        #expect(try Data(contentsOf: theirs) == Data("theirs".utf8))
    }
}

/// Case 6: the cancellation of the saver reaches through the finisher.
@Suite struct CancellingThroughTheFinisher {
    @Test func theSaveLeavesNoFileAndTheSessionAsItWas() throws {
        let s = try Scratch()
        defer { s.remove() }
        let before = s.contents(s.folder)
        let finisher = s.finisher(try s.settings(), name: "p.png")
        let pages = try s.pages
        // Cancelled once the files are written, before the last is moved.
        let asked = Locked(0)
        let error = #expect(throws: Saver.SaveError.self) {
            try finisher.save(pages.files, scanDate: Date(), typed: nil, cancelled: {
                asked.value += 1
                return asked.value == pages.count * 2
            })
        }
        #expect(error?.kind == .cancelled)
        #expect(asked.value == pages.count * 2)
        #expect(s.outputNames.isEmpty)
        #expect(s.contents(s.folder) == before)
    }

    @Test func theTextPassLeavesTheSavedFileAsItWas() throws {
        let s = try Scratch()
        defer { s.remove() }
        let settings = try s.settings(["ocr.sidecar": .string("md")])
        let finisher = s.finisher(settings)
        let pages = try s.pages
        let saved = try finisher.save(pages.files, scanDate: Date(), typed: nil)
        let bytes = try Data(contentsOf: saved.files[0])
        let box = TextQuad(x: 10, y: 10, width: 100, height: 20)
        let text = PageText(width: 200, height: 150, resolution: 150, source: "test",
                            lines: [TextLine(text: "Quartz", confidence: 1, box: box, words: [TextWord(text: "Quartz", box: box)])])
        let error = #expect(throws: Saver.SaveError.self) {
            // Asked before each of the four pages, before the sidecar, and then
            // before the first move, which is cancelled.
            try finisher.addText(Array(repeating: text, count: pages.count), pages: pages.files, to: saved,
                                 cancelled: cancelling(at: pages.count + 2))
        }
        #expect(error?.kind == .cancelled)
        #expect(try Data(contentsOf: saved.files[0]) == bytes)
        #expect(s.outputNames == ["doc.pdf"])
    }
}

/// ImageIO writes under a name of its own and leaves that file when the
/// writing stops before the end: none is left.
@Suite struct ImageFilesThatStopHalfway {
    @Test(arguments: ["doc.tif", "p.png"])
    func leaveNoFileWhenCancelledAtAnyPage(name: String) throws {
        let s = try Scratch()
        defer { s.remove() }
        let finisher = s.finisher(try s.settings(), name: name)
        let pages = try s.pages
        for at in 1...pages.count {
            let error = #expect(throws: Saver.SaveError.self) {
                try finisher.save(pages.files, scanDate: Date(), typed: nil, cancelled: cancelling(at: at))
            }
            #expect(error?.kind == .cancelled)
            #expect(s.outputNames.isEmpty, "cancelled at \(at): \(s.outputNames)")
        }
    }

    @Test func leaveNoFileWhenAPageCannotBeRead() throws {
        let s = try Scratch()
        defer { s.remove() }
        let pages = try s.pages
        try Data("P6\n200 150\n255\n".utf8).write(to: pages.files[2].url)
        let error = #expect(throws: Saver.SaveError.self) {
            try s.finisher(try s.settings(), name: "doc.tif").save(pages.files, scanDate: Date(), typed: nil)
        }
        #expect(error?.kind == .source)
        #expect(s.outputNames.isEmpty, "\(s.outputNames)")
    }
}

/// Cancels at the `at`-th question, counting from 1.
private func cancelling(at: Int) -> @Sendable () -> Bool {
    let count = Locked(0)
    return {
        count.value += 1
        return count.value == at
    }
}

/// A value that hooks set and tests read.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// The pages of a TIFF of several pages wait in temporary files on the
/// session's volume: in the folder of the pages saved, never in the system
/// temporary directory or at the destination.
@Suite(.serialized) struct TheTemporaryFilesOfATIFF {
    private func page(_ value: UInt8) -> RasterPage {
        RasterPage(kind: .gray, width: 40, height: 30, resolution: 150, pixels: [UInt8](repeating: value, count: 1200))
    }

    @Test func areInTheFolderTheyAreGiven() throws {
        let s = try Scratch()
        defer { s.remove() }
        let scratch = s.base.appending(path: "scratch")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        let options = ImageFileOptions(jpegQuality: 80, tiffCompression: .lzw, scratchDirectory: scratch)
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: scratch.path)
        let file = s.output.appending(path: "doc.tif")
        try ImageIOEncoder().write(pageCount: 2, to: file, format: .tiff, options: options) { self.page(UInt8(100 + $0)) }
        // A file came and went in the folder, and none stayed.
        let modified = try #require(try FileManager.default.attributesOfItem(atPath: scratch.path)[.modificationDate] as? Date)
        #expect(modified > old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
        #expect(s.outputNames == ["doc.tif"])

        // The same folder read-only: the write fails, though the destination
        // and the system temporary directory are writable.
        #expect(chmod(scratch.path, 0o555) == 0)
        defer { chmod(scratch.path, 0o755) }
        let other = s.output.appending(path: "other.tif")
        do {
            try ImageIOEncoder().write(pageCount: 2, to: other, format: .tiff, options: options) { self.page(UInt8(100 + $0)) }
            Issue.record("the pages cannot wait in a read-only folder")
        } catch {
            #expect(error.scratch)
            #expect(error.message == "cannot create a temporary file for a page in \(scratch.path): Permission denied")
        }
    }

    /// The saver gives the encoder the folder of the pages.
    @Test func areInTheSessionFolderAndAFailureThereFailsTheSave() throws {
        let s = try Scratch()
        defer { s.remove() }
        let pages = try s.pages
        #expect(chmod(s.folder.path, 0o555) == 0)
        let error = #expect(throws: Saver.SaveError.self) {
            try s.finisher(try s.settings(), name: "doc.tif").save(pages.files, scanDate: Date(), typed: nil)
        }
        #expect(error?.kind == .source)
        #expect(error?.message == "cannot create a temporary file for a page in \(s.folder.path): Permission denied")
        #expect(s.outputNames.isEmpty, "\(s.outputNames)")
        let exit = ScanSnapCommand.failure(try #require(error), folder: s.folder)
        #expect(exit.status == .error)
        #expect(exit.message.hasSuffix("to save them: scansnap --reprocess \(s.folder.path)"))
    }

    /// The whole command: `--reprocess` of a session whose folder cannot
    /// hold the temporary files exits 1 with the way back, and saves
    /// nothing.
    @Test func cannotBeWrittenTheReprocessFails() async throws {
        let s = try Scratch()
        defer { s.remove() }
        let before = s.contents(s.folder)
        #expect(chmod(s.folder.path, 0o555) == 0)
        let status = await CLI.run(["--reprocess", s.folder.path, "-d", s.output.path, "-n", "doc", "--format", "tiff",
                                    "--raw", "--no-ocr", "--quiet"],
                                   configDirectory: s.config, sessionRoot: s.root)
        #expect(status == ExitStatus.error.rawValue)
        #expect(s.outputNames.isEmpty)
        #expect(s.contents(s.folder) == before)
    }
}

/// Recognition that never answers.
private struct Stuck: TextRecognizer {
    func recognize(_ page: RasterPage, languages: [String]?) throws -> PageText {
        Thread.sleep(forTimeInterval: 30)
        throw CancellationError()
    }
}

/// Recognition that stops answering gives up on the page after its limit
/// and does not ask again for the pages after it: they have no text, a
/// warning names each and says how to add it, and the save goes on.
@Suite struct RecognitionThatStopsAnswering {
    @Test func leavesThePagesWithoutTextAndTheSaveGoesOn() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "scansnap-stuck-text-\(UUID().uuidString)")
        let output = folder.appending(path: "out")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings
        var page = settings.page
        page.rotate = .degrees(0)
        page.rotateBack = .degrees(0)
        var recognition = ProcessingQueue.Recognition(recognizer: Stuck(), settings: settings.ocr)
        recognition.bound = ServiceBound("text recognition", seconds: 0.3)
        let messages = Capture()
        let console = Console(level: .normal, sink: messages)
        let queue = ProcessingQueue(processor: PageProcessor(page: page, calibration: .none, orientation: nil), folder: folder,
                                    console: console, recognition: recognition)
        for sheet in 1...3 {
            let file = folder.appending(path: SessionFolder.fileName(sheet: sheet, side: .front))
            try ProcessingQueue.writePPM(frame(), to: file)
            queue.submit(sheet: sheet, pages: [(side: .front, file: file, resolution: 100)])
        }
        let start = Date()
        let entries = await queue.finish(order: .normal, blank: .keep, sides: .front)
        var finisher = Finisher(settings: settings, output: output.appending(path: "doc.pdf").path, formatIsFixed: false,
                                workingDirectory: output, encoder: ImageIOEncoder())
        finisher.recognition = recognition
        let pages = ScanSnapCommand.Pages(files: entries.map { ($0.file, $0.resolution) }, queue: queue, entries: entries)
        let stdout = Capture()
        try await ScanSnapCommand.save(pages, folder: folder, typed: nil, scanDate: nil, finisher: finisher,
                                       console: console, stdout: stdout)
        // Unbounded, the first page alone would take 30 s; processing takes
        // most of the time here in a debug build.
        #expect(Date().timeIntervalSince(start) < 30)
        #expect(stdout.text == output.appending(path: "doc.pdf").path + "\n")
        let again = "to add it: scansnap --reprocess \(ScanSnapCommand.shellQuoted(folder.path))"
        let timedOut = messages.text.components(separatedBy: "no answer from text recognition within 0 s, the page has no text layer; " + again).count - 1
        let skipped = messages.text.components(separatedBy: "no text, since text recognition stopped answering on an earlier page; " + again).count - 1
        #expect(timedOut >= 1 && timedOut + skipped == 3, "\(messages.text)")
        let raw = String(decoding: try Data(contentsOf: output.appending(path: "doc.pdf")), as: UTF8.self)
        #expect(raw.contains("/Count 3") && !raw.contains("/Font << /F0"))
    }
}
