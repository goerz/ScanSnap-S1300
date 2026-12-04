// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// How a save fails, with the fault injected: the raw pages stay, nothing is
// left under the final name or a temporary name, files that were there
// before are left as they were, and the error says what happened.

import Foundation
import Testing
@testable import ScanSnapCore

private func defaults(_ overrides: [String: TOMLValue] = [:]) throws -> Settings {
    let list = overrides.map { Override(path: $0.key, value: $0.value, option: "--set") }
    return try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: list).settings
}

/// Raw pages in one folder and an output folder next to it.
private struct Workspace {
    let base: URL
    let raw: URL
    let output: URL
    let pages: [(url: URL, resolution: Int)]

    /// `count` gray pages of 30 x 20 pixels, page n all of value 10 n.
    init(pages count: Int = 3) throws {
        base = FileManager.default.temporaryDirectory.appending(path: "scansnap-save-\(UUID().uuidString)")
        raw = base.appending(path: "session")
        output = base.appending(path: "out")
        for url in [raw, output] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        var pages: [(url: URL, resolution: Int)] = []
        for number in 1...count {
            let url = raw.appending(path: "sheet-\(number).ppm")
            var data = Data("P6\n30 20\n255\n".utf8)
            data.append(contentsOf: [UInt8](repeating: UInt8(10 * number), count: 30 * 20 * 3))
            try data.write(to: url)
            pages.append((url, 300))
        }
        self.pages = pages
    }

    /// Removes everything, after making the folders writable again.
    func remove() {
        for url in [base, raw, output] { chmod(url.path, 0o755) }
        try? FileManager.default.removeItem(at: base)
    }

    /// The names in the output folder, hidden ones included, sorted.
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: output.path)) ?? []).sorted() }

    /// The raw pages are all there, as written.
    var rawPagesAreIntact: Bool {
        pages.enumerated().allSatisfy { index, page in
            (try? Data(contentsOf: page.url))?.suffix(30 * 20 * 3) == Data(repeating: UInt8(10 * (index + 1)), count: 30 * 20 * 3)
        }
    }

    func plan(_ format: Settings.Format, split: Int = 0, stem: String = "doc") -> OutputPlan {
        OutputPlan(directory: output, stem: stem, format: format, pageCount: pages.count, split: split, counterDigits: 3)
    }
}

/// An encoder with hooks for injecting faults. JPEG data names the page's
/// gray value; image files hold a line per page, written as each page
/// comes.
private final class HookedEncoder: ImageEncoder, @unchecked Sendable {
    private let lock = NSLock()
    private var jpegCount = 0
    /// Called before the JPEG of a page is made, with its number in this
    /// encoder's life, from 1.
    let beforeJPEG: @Sendable (Int) throws(EncodeError) -> Void
    /// Called after each page is written to an image file, with the page's
    /// index in the file and the file.
    let afterPage: @Sendable (Int, URL) throws(EncodeError) -> Void

    init(beforeJPEG: @escaping @Sendable (Int) throws(EncodeError) -> Void = { _ in },
         afterPage: @escaping @Sendable (Int, URL) throws(EncodeError) -> Void = { _, _ in }) {
        self.beforeJPEG = beforeJPEG
        self.afterPage = afterPage
    }

    func jpeg(_ page: RasterPage, quality: Int) throws(EncodeError) -> Data {
        let number = lock.withLock {
            jpegCount += 1
            return jpegCount
        }
        try beforeJPEG(number)
        return Data("JPEG \(page.pixels[0])".utf8)
    }

    func write(_ pages: [RasterPage], to url: URL, format: Settings.Format, options: ImageFileOptions) throws(EncodeError) {
        throw EncodeError("the saver asks for the pages one at a time")
    }

    func write(pageCount: Int, to url: URL, format: Settings.Format, options: ImageFileOptions,
               page: (Int) throws(EncodeError) -> RasterPage) throws(EncodeError) {
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else {
            throw EncodeError("cannot create \(url.path)")
        }
        defer { try? handle.close() }
        for index in 0..<pageCount {
            let value = try page(index).pixels[0]
            do {
                try handle.write(contentsOf: Data("page \(value)\n".utf8))
            } catch {
                throw EncodeError("\(error.localizedDescription)")
            }
            try afterPage(index, url)
        }
    }
}

private func size(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? -1
}

/// Case 1: the destination goes away, or becomes read-only, after the
/// session started.
@Suite struct ADestinationThatGoesAway {
    @Test func aRemovedDestinationIsAnErrorBeforeAnythingIsWritten() throws {
        let w = try Workspace()
        defer { w.remove() }
        try FileManager.default.removeItem(at: w.output)
        let saver = Saver(settings: try defaults(), encoder: HookedEncoder())
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: w.plan(.pdf), metadata: nil) }
        #expect(error?.kind == .destination)
        #expect(error?.message == "the directory \(w.output.path) does not exist")
        #expect(!FileManager.default.fileExists(atPath: w.output.path))
        #expect(w.rawPagesAreIntact)
    }

    @Test(arguments: [Settings.Format.pdf, .tiff, .png])
    func aReadOnlyDestinationGetsNoFile(format: Settings.Format) throws {
        let w = try Workspace()
        defer { w.remove() }
        #expect(chmod(w.output.path, 0o555) == 0)
        let saver = Saver(settings: try defaults(), encoder: HookedEncoder())
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: w.plan(format), metadata: nil) }
        #expect(error?.kind == .destination)
        #expect(error?.message.hasPrefix(w.output.path + ": ") == true)
        #expect(w.names.isEmpty)
        #expect(w.rawPagesAreIntact)
    }

    /// The directory goes while the PDF is written, the file still open:
    /// the move into place fails, and nothing comes back.
    @Test func aDestinationRemovedDuringTheSaveGetsNoFile() throws {
        let w = try Workspace()
        defer { w.remove() }
        let output = w.output
        let encoder = HookedEncoder(beforeJPEG: { number in
            if number == 2 { try? FileManager.default.removeItem(at: output) }
        })
        let saver = Saver(settings: try defaults(), encoder: encoder)
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: w.plan(.pdf), metadata: nil) }
        #expect(error?.kind == .destination)
        #expect(error?.message == "cannot save \(w.output.path)/doc.pdf: No such file or directory")
        #expect(!FileManager.default.fileExists(atPath: w.output.path))
        #expect(w.rawPagesAreIntact)
    }
}

extension ADestinationThatGoesAway {
    /// The directory turns read-only while the PDF is written: the move
    /// fails, and the temporary file cannot be removed, which the error
    /// says.
    @Test func aDestinationMadeReadOnlyDuringTheSaveNamesTheFileLeft() throws {
        let w = try Workspace()
        defer { w.remove() }
        let output = w.output
        let encoder = HookedEncoder(beforeJPEG: { number in
            if number == 2 { chmod(output.path, 0o555) }
        })
        let saver = Saver(settings: try defaults(), encoder: encoder)
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: w.plan(.pdf), metadata: nil) }
        let temporary = Saver.temporary(for: w.output.appending(path: "doc.pdf"))
        #expect(error?.kind == .destination)
        #expect(error?.message == "cannot save \(w.output.path)/doc.pdf: Permission denied; could not remove \(temporary.path)")
        #expect(error?.leftovers == [temporary])
        #expect(w.names == [temporary.lastPathComponent])
        #expect(w.rawPagesAreIntact)
    }
}

/// Case 2: the volume fills up while a file is half written.
@Suite struct AFullVolume {
    @Test func halfwayThroughAPDF() throws {
        let w = try Workspace()
        defer { w.remove() }
        var saver = Saver(settings: try defaults(), encoder: HookedEncoder())
        saver.volumeCapacity = 400
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: w.plan(.pdf), metadata: nil) }
        #expect(error?.kind == .destination)
        #expect(error?.message == "\(w.output.path): write failed: No space left on device")
        #expect(w.names.isEmpty)
        #expect(w.rawPagesAreIntact)
    }

    @Test(arguments: [Settings.Format.tiff, .png])
    func halfwayThroughAnImageFile(format: Settings.Format) throws {
        let w = try Workspace()
        defer { w.remove() }
        let written = Locked(-1)
        let encoder = HookedEncoder(afterPage: { index, url throws(EncodeError) in
            // The last page of the file is partly written.
            if index == (format == .tiff ? 1 : 0) && url.lastPathComponent.contains(format == .tiff ? "doc" : "doc-002") {
                written.value = size(url)
                throw EncodeError(String(cString: strerror(ENOSPC)))
            }
        })
        let saver = Saver(settings: try defaults(), encoder: encoder)
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: w.plan(format), metadata: nil) }
        #expect(written.value > 0, "a file was partly written when the failure came")
        #expect(error?.kind == .destination)
        #expect(error?.message == "\(w.output.path): No space left on device")
        #expect(w.names.isEmpty)
        #expect(w.rawPagesAreIntact)
    }
}

/// Case 3: another file takes the name between the plan and the move.
@Suite struct AFileThatTakesTheName {
    @Test func isNeverOverwritten() throws {
        let w = try Workspace()
        defer { w.remove() }
        let theirs = w.output.appending(path: "doc.pdf")
        let encoder = HookedEncoder(beforeJPEG: { number in
            if number == 1 { try? Data("theirs".utf8).write(to: theirs) }
        })
        let saver = Saver(settings: try defaults(), encoder: encoder)
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: w.plan(.pdf), metadata: nil) }
        #expect(error?.kind == .exists)
        #expect(error?.message == "cannot save \(theirs.path): it exists")
        #expect(try Data(contentsOf: theirs) == Data("theirs".utf8))
        #expect(w.names == ["doc.pdf"])
        #expect(w.rawPagesAreIntact)
    }

    @Test func isReplacedWithOverwrite() throws {
        let w = try Workspace()
        defer { w.remove() }
        let theirs = w.output.appending(path: "doc.pdf")
        let encoder = HookedEncoder(beforeJPEG: { number in
            if number == 1 { try? Data("theirs".utf8).write(to: theirs) }
        })
        let saver = Saver(settings: try defaults(["output.overwrite": .bool(true)]), encoder: encoder)
        #expect(try saver.save(w.pages, plan: w.plan(.pdf), metadata: nil) == [theirs])
        let saved = try Data(contentsOf: theirs)
        #expect(saved.starts(with: Data("%PDF-".utf8)) && String(decoding: saved, as: UTF8.self).contains("/Count 3"))
        #expect(w.names == ["doc.pdf"])
    }
}

/// Text for every page: one word.
private func texts(_ count: Int) -> [PageText?] {
    let line = TextLine(text: "Quartz", confidence: 1, box: TextQuad(x: 0.1, y: 0.1, width: 0.5, height: 0.1),
                        words: [TextWord(text: "Quartz", box: TextQuad(x: 0.1, y: 0.1, width: 0.5, height: 0.1))])
    return Array(repeating: PageText(width: 30, height: 20, resolution: 300, source: "test", lines: [line]), count: count)
}

/// Case 4: the text pass after the save fails.
@Suite struct ATextPassThatFails {
    @Test(arguments: ["encoder", "read-only"])
    func leavesTheSavedFilesAsTheyWere(fault: String) throws {
        let w = try Workspace()
        defer { w.remove() }
        // The save makes three JPEGs, the text pass the next ones.
        let encoder = HookedEncoder(beforeJPEG: { number throws(EncodeError) in
            if fault == "encoder" && number == 5 { throw EncodeError("no JPEG today") }
        })
        let saver = Saver(settings: try defaults(["ocr.sidecar": .string("txt")]), encoder: encoder)
        let plan = w.plan(.pdf)
        let saved = try saver.save(w.pages, plan: plan, metadata: nil)
        let before = try Data(contentsOf: saved[0])
        if fault == "read-only" { #expect(chmod(w.output.path, 0o555) == 0) }
        let error = #expect(throws: Saver.SaveError.self) {
            try saver.addText(texts(3), pages: w.pages, plan: plan, metadata: nil)
        }
        #expect(error?.message.isEmpty == false)
        #expect(try Data(contentsOf: saved[0]) == before)
        #expect(w.names == ["doc.pdf"])
        #expect(w.rawPagesAreIntact)
    }
}

/// A sidecar whose name a file took after the save: the PDF gets its text
/// layer all the same, and the file there stays as it was.
@Suite struct ASidecarThatCannotBeWritten {
    @Test func doesNotKeepTheTextFromThePDF() throws {
        let w = try Workspace()
        defer { w.remove() }
        let saver = Saver(settings: try defaults(["ocr.sidecar": .string("txt")]), encoder: HookedEncoder())
        let plan = w.plan(.pdf)
        let saved = try saver.save(w.pages, plan: plan, metadata: nil)
        let theirs = w.output.appending(path: "doc.txt")
        try Data("theirs".utf8).write(to: theirs)
        let added = try saver.addText(texts(3), pages: w.pages, plan: plan, metadata: nil)
        #expect(added.sidecars.isEmpty)
        #expect(added.failedSidecars.map(\.url) == [theirs])
        #expect(added.failedSidecars.first?.error.kind == .exists)
        #expect(String(decoding: try Data(contentsOf: saved[0]), as: UTF8.self).contains("/Font << /F0"))
        #expect(try Data(contentsOf: theirs) == Data("theirs".utf8))
        #expect(w.names == ["doc.pdf", "doc.txt"])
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

/// Case 5: a save into several files fails partway.
@Suite struct ASaveIntoSeveralFilesThatFailsPartway {
    @Test(arguments: [(Settings.Format.png, 0), (.pdf, 1), (.tiff, 1)])
    func takesBackTheFilesItMoved(format: Settings.Format, split: Int) throws {
        let w = try Workspace()
        defer { w.remove() }
        let plan = w.plan(format, split: split)
        let other = w.output.appending(path: "other.txt")
        try Data("other".utf8).write(to: other)
        // The third name is taken while the files are written.
        let theirs = plan.files[2].url
        let encoder = HookedEncoder(beforeJPEG: { _ in try? Data("theirs".utf8).write(to: theirs) },
                                    afterPage: { _, _ in try? Data("theirs".utf8).write(to: theirs) })
        let saver = Saver(settings: try defaults(), encoder: encoder)
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: plan, metadata: nil) }
        #expect(error?.kind == .exists)
        #expect(error?.leftovers == [])
        #expect(w.names == [theirs.lastPathComponent, "other.txt"].sorted())
        #expect(try Data(contentsOf: theirs) == Data("theirs".utf8))
        #expect(try Data(contentsOf: other) == Data("other".utf8))
        #expect(w.rawPagesAreIntact)
    }

    /// With `output.overwrite`, a file the save replaced before it failed
    /// gets its previous version back.
    @Test func givesBackWhatItReplaced() throws {
        let w = try Workspace()
        defer { w.remove() }
        let plan = w.plan(.png)
        let first = plan.files[0].url
        try Data("old 1".utf8).write(to: first)
        // A folder of the third name: the move fails.
        let folder = plan.files[2].url
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("inside".utf8).write(to: folder.appending(path: "inside.txt"))
        let saver = Saver(settings: try defaults(["output.overwrite": .bool(true)]), encoder: HookedEncoder())
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: plan, metadata: nil) }
        #expect(error?.kind == .destination)
        #expect(error?.leftovers == [])
        #expect(w.names == ["doc-001.png", "doc-003.png"])
        #expect(try Data(contentsOf: first) == Data("old 1".utf8))
        #expect(try Data(contentsOf: folder.appending(path: "inside.txt")) == Data("inside".utf8))
    }
}

/// Cancels at the `at`-th question, counting from 1.
private func cancelling(at: Int, also action: @escaping @Sendable () -> Void = {}) -> @Sendable () -> Bool {
    let count = Locked(0)
    return {
        count.value += 1
        guard count.value == at else { return false }
        action()
        return true
    }
}

/// Case 6: Ctrl+C while the files are written, at every point the saver
/// asks.
@Suite struct ACancelledSave {
    /// The plans, and how often the saver asks: before each of the three
    /// pages and before each file is moved.
    static let plans: [(Settings.Format, Int)] = [(.pdf, 0), (.pdf, 1), (.png, 0), (.tiff, 0), (.tiff, 2)]

    @Test(arguments: plans, [false, true])
    func leavesNoFileAtAnyPoint(plan: (format: Settings.Format, split: Int), overwrite: Bool) throws {
        let w = try Workspace()
        defer { w.remove() }
        let plan = w.plan(plan.format, split: plan.split)
        let other = w.output.appending(path: "other.txt")
        try Data("other".utf8).write(to: other)
        // With output.overwrite, the first file exists and is replaced.
        let first = plan.files[0].url
        if overwrite { try Data("old".utf8).write(to: first) }
        let before = w.names
        let settings = try defaults(["output.overwrite": .bool(overwrite)])
        let questions = w.pages.count + plan.files.count
        for at in 1...questions {
            let saver = Saver(settings: settings, encoder: HookedEncoder(), cancelled: cancelling(at: at))
            let error = #expect(throws: Saver.SaveError.self, "cancelled at \(at)") {
                try saver.save(w.pages, plan: plan, metadata: nil)
            }
            #expect(error?.kind == .cancelled)
            #expect(error?.message == "cancelled")
            #expect(w.names == before, "cancelled at \(at)")
            #expect(try Data(contentsOf: other) == Data("other".utf8))
            if overwrite { #expect(try Data(contentsOf: first) == Data("old".utf8), "cancelled at \(at)") }
            #expect(w.rawPagesAreIntact)
        }
        // Asked no more than that: past the last question, the save is done.
        let saver = Saver(settings: settings, encoder: HookedEncoder(), cancelled: cancelling(at: questions + 1))
        #expect(try saver.save(w.pages, plan: plan, metadata: nil) == plan.files.map(\.url))
    }

    /// A file it cannot take back (the folder turned read-only) is named.
    @Test func namesAFileItCannotRemove() throws {
        let w = try Workspace()
        defer { w.remove() }
        let plan = w.plan(.png)
        let output = w.output
        // Three pages, then the moves: cancelled before the third.
        let saver = Saver(settings: try defaults(), encoder: HookedEncoder(),
                          cancelled: cancelling(at: 6) { chmod(output.path, 0o555) })
        let error = #expect(throws: Saver.SaveError.self) { try saver.save(w.pages, plan: plan, metadata: nil) }
        let urls = plan.files.map(\.url)
        let left = [urls[1], urls[0], Saver.temporary(for: urls[2])]
        #expect(error?.kind == .cancelled)
        #expect(error?.leftovers == left)
        #expect(error?.message == "cancelled; could not remove " + left.map(\.path).joined(separator: ", "))
        #expect(w.names == left.map(\.lastPathComponent).sorted())
    }

    /// The text pass of a split PDF with sidecars: cancelled at any point,
    /// the saved files stay as they were, without the new text.
    @Test func ofTheTextLeavesTheSavedFilesAsTheyWere() throws {
        let w = try Workspace()
        defer { w.remove() }
        let settings = try defaults(["ocr.sidecar": .string("txt")])
        let plan = w.plan(.pdf, split: 1)
        let saved = try Saver(settings: settings, encoder: HookedEncoder()).save(w.pages, plan: plan, metadata: nil)
        let before = Dictionary(uniqueKeysWithValues: try saved.map { ($0, try Data(contentsOf: $0)) })
        let names = w.names
        // Before each page, before each sidecar, and before each of the six
        // moves.
        let questions = 3 + 3 + 6
        for at in 1...questions {
            let saver = Saver(settings: settings, encoder: HookedEncoder(), cancelled: cancelling(at: at))
            let error = #expect(throws: Saver.SaveError.self, "cancelled at \(at)") {
                try saver.addText(texts(3), pages: w.pages, plan: plan, metadata: nil)
            }
            #expect(error?.kind == .cancelled)
            #expect(w.names == names, "cancelled at \(at)")
            for (url, data) in before { #expect(try Data(contentsOf: url) == data, "cancelled at \(at)") }
        }
        let saver = Saver(settings: settings, encoder: HookedEncoder(), cancelled: cancelling(at: questions + 1))
        #expect(try saver.addText(texts(3), pages: w.pages, plan: plan, metadata: nil).sidecars.count == 3)
        #expect(try saved.allSatisfy { String(decoding: try Data(contentsOf: $0), as: UTF8.self).contains("/Font << /F0") })
    }
}
