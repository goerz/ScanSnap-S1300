// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore
import ScanSnapImaging

/// Processes sheets in the background as they arrive, and keeps the
/// results in the session folder's `processed/` folder until the save. Both
/// sides of a sheet are prepared first, front before back (the back takes
/// the front's size), and then finished, each with the other's
/// continuous-tone page for telling show-through from its own marks.
final class ProcessingQueue: @unchecked Sendable {
    /// Text recognition with its settings.
    struct Recognition: Sendable {
        let recognizer: any TextRecognizer
        let settings: Settings.OCR
        /// The limit on each page's recognition.
        var bound = ServiceBound("text recognition", seconds: ServiceBound.recognitionSeconds)

        /// The pages that get text are the first `ocr.pages` of the
        /// document.
        var limit: Int? {
            switch settings.pages {
            case .all: nil
            case .first: 1
            case let .count(n): n
            }
        }

        var languages: [String]? {
            if case let .tags(tags) = settings.languages { tags } else { nil }
        }
    }


    struct Entry: Sendable {
        let sheet: Int
        let side: Side
        /// The page to save: the processed file, or the raw one when
        /// processing changed nothing.
        let file: URL
        let resolution: Int
        let blank: Bool
        /// The faint share of a blank page with marks above the noise floor.
        var faint: Double? = nil
        var record: [String: TOMLValue]
        /// What to say about the page once it is known to stay.
        var notes: [String] = []
    }

    static let folderName = "processed"
    /// The recognized text, one JSON file per page, named after its raw
    /// page: kept with the session, so that the text of a document can be
    /// written again without recognizing it again.
    static let textFolderName = "text"

    private let processor: PageProcessor
    private let folder: URL
    private let console: Console
    /// Blocks until the raw pages queued so far are on disk.
    private let waitForFiles: @Sendable () -> Void
    private let operations: OperationQueue
    private let lock = NSLock()
    private var entries: [Entry] = []
    private let recognition: Recognition?
    /// Recognition runs on its own queue, behind the page processing (tests
    /// suspend it).
    let textOperations: OperationQueue
    private var texts: [String: PageText] = [:]
    /// For naming: the sheets submitted and those whose pages are all
    /// processed, the recognition of each page, and whom to tell when a
    /// page or its text is done.
    private var submitted: [Int] = []
    private var finishedSheets: Set<Int> = []
    private var textOperationsByKey: [String: Operation] = [:]
    private var onChange: (@Sendable () -> Void)?
    /// The heads whose light columns were warned about: the calibration
    /// is per batch, so the same columns come back on every sheet, and
    /// the warning is given at the first.
    private var lightColumnsWarned: Set<Side> = []
    /// Sheets already warned about as turned during the feed.
    private var turnedWarned: Set<Int> = []
    /// For `ocr.pages`: the pages that are not blank, per sheet, and the
    /// recognitions waiting for the sheets before theirs (`startDueTexts`).
    private var inkedPages: [Int: Int] = [:]
    private var pendingTexts: [(sheet: Int, key: String, operation: Operation)] = []
    /// A page that should have had text has none: the session folder is
    /// needed to add it.
    private var textMissing = false

    init(processor: PageProcessor, folder: URL, console: Console, recognition: Recognition? = nil,
         waitForFiles: @escaping @Sendable () -> Void = {}) {
        self.processor = processor
        self.recognition = recognition
        self.folder = folder
        self.console = console
        self.waitForFiles = waitForFiles
        operations = OperationQueue()
        // The resampler spreads each page over the cores already; two sheets
        // at a time keep them busy without starving the USB thread.
        operations.maxConcurrentOperationCount = 2
        operations.qualityOfService = .utility
        textOperations = OperationQueue()
        textOperations.maxConcurrentOperationCount = 2
        textOperations.qualityOfService = .utility
        try? FileManager.default.removeItem(at: folder.appending(path: Self.folderName))
        if recognition != nil { try? FileManager.default.removeItem(at: folder.appending(path: Self.textFolderName)) }
    }

    /// Called whenever a page is processed or its text recognized.
    func observe(_ change: @escaping @Sendable () -> Void) {
        lock.withLock { onChange = change }
    }

    private func changed() {
        let change = lock.withLock { onChange }
        change?()
    }

    /// The pages processed so far in reading order, up to the first sheet
    /// not yet done, each with its text: nil while it is being recognized,
    /// an empty page where none is coming (recognition off or failed, or
    /// past `ocr.pages`). Blank pages, by their own measure, carry no text.
    func snapshot(order: Settings.DuplexOrder) -> [(text: PageText?, blank: Bool)] {
        lock.withLock {
            var done: [Entry] = []
            let bySheet = Dictionary(grouping: entries, by: \.sheet)
            for sheet in submitted.sorted() {
                guard finishedSheets.contains(sheet) else { break }
                done += bySheet[sheet] ?? []
            }
            return Self.ordered(done, order: order).map { entry in
                let key = entry.file.deletingPathExtension().lastPathComponent
                if entry.blank { return (nil, true) }
                if let text = texts[key] { return (text, false) }
                if let operation = textOperationsByKey[key], !operation.isFinished { return (nil, false) }
                if pendingTexts.contains(where: { $0.key == key }) { return (nil, false) }
                return (Self.noText, false)
            }
        }
    }

    static let noText = PageText(width: 1, height: 1, resolution: 1, source: "none", lines: [])

    static func ordered(_ entries: [Entry], order: Settings.DuplexOrder) -> [Entry] {
        entries.sorted { a, b in
            let rank: (Side) -> Int = { side in (side == .front) == (order == .normal) ? 0 : 1 }
            return (a.sheet, rank(a.side)) < (b.sheet, rank(b.side))
        }
    }

    /// Every page once processed, in reading order, blank ones included.
    func processed(order: Settings.DuplexOrder) async -> [Entry] {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let operations = self.operations
            DispatchQueue.global(qos: .userInitiated).async {
                operations.waitUntilAllOperationsAreFinished()
                done.resume()
            }
        }
        return Self.ordered(lock.withLock { entries }, order: order)
    }

    /// The text of one page, once recognized; an empty page where none is
    /// coming.
    func text(for entry: Entry) async -> PageText {
        let key = entry.file.deletingPathExtension().lastPathComponent
        if let operation = lock.withLock({ textOperationsByKey[key] }) {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    operation.waitUntilFinished()
                    done.resume()
                }
            }
        }
        return lock.withLock { texts[key] } ?? Self.noText
    }

    /// Queues one sheet's raw pages.
    func submit(sheet: Int, pages: [(side: Side, file: URL, resolution: Int)]) {
        lock.withLock { submitted.append(sheet) }
        operations.addOperation { [self] in
            waitForFiles()
            let sorted = pages.sorted(by: { ($0.side == .front ? 0 : 1) < ($1.side == .front ? 0 : 1) })
            func raw(_ side: Side) -> RasterPage? {
                guard let page = sorted.first(where: { $0.side == side }) else { return nil }
                do {
                    return try RasterPage.readPPM(page.file, resolution: page.resolution)
                } catch {
                    console.warning("sheet \(sheet) \(side.rawValue): \(error.message); saved as scanned")
                    return nil
                }
            }
            var sides = processor.prepareSheet(front: raw(.front), back: raw(.back))
            // Each side's continuous-tone page is all the other side needs
            // of it, so a side is let go once finished.
            let tones = (front: sides.front?.tones, back: sides.back?.tones)
            for page in sorted {
                let prepared: PreparedSide?
                if page.side == .front { (prepared, sides.front) = (sides.front, nil) } else { (prepared, sides.back) = (sides.back, nil) }
                let entry = finish(sheet: sheet, side: page.side, file: page.file, resolution: page.resolution,
                                   prepared: prepared, other: page.side == .front ? tones.back : tones.front)
                lock.withLock { entries.append(entry) }
            }
            lock.withLock { _ = finishedSheets.insert(sheet) }
            startDueTexts()
            changed()
        }
    }

    /// Queues every page of a session record, for `--reprocess`.
    func submit(_ record: SessionRecord) {
        let sheets = Dictionary(grouping: record.pages, by: \.sheet)
        for sheet in sheets.keys.sorted() {
            submit(sheet: sheet, pages: sheets[sheet]!.map { ($0.side, $0.file, $0.resolution) })
        }
    }

    /// Waits for the queue; returns the pages in reading order without the
    /// ones `page.blank` leaves out, and writes `processing.toml` in the
    /// session folder.
    func finish(order: Settings.DuplexOrder, blank: Settings.Blank, sides: Settings.Sides) async -> [Entry] {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let operations = self.operations
            DispatchQueue.global(qos: .userInitiated).async {
                operations.waitUntilAllOperationsAreFinished()
                done.resume()
            }
        }
        let all = lock.withLock { entries }.sorted { a, b in
            let rank: (Side) -> Int = { side in (side == .front) == (order == .normal) ? 0 : 1 }
            return (a.sheet, rank(a.side)) < (b.sheet, rank(b.side))
        }
        let pages = all.map { BlankDecision.Page(sheet: $0.sheet, side: $0.side, blank: $0.blank, faint: $0.faint) }
        let decision = BlankDecision.decide(pages, mode: blank, sides: sides)
        // Notes about a page that is left out matter only with -v.
        for (index, entry) in all.enumerated() {
            for note in entry.notes {
                if decision.drop.contains(index) { console.detail(note) } else { console.status(note) }
            }
        }
        if let report = decision.report { console.status(report) }
        for note in BlankDecision.faintDrops(pages, drop: decision.drop) { console.warning(note) }
        writeRecord(all.enumerated().map { index, entry in
            var entry = entry
            entry.record["left_out"] = .bool(decision.drop.contains(index))
            return entry
        })
        return all.indices.filter { !decision.drop.contains($0) }.map { all[$0] }
    }

    private func finish(sheet: Int, side: Side, file: URL, resolution: Int, prepared: PreparedSide?,
                        other: RasterPage?) -> Entry {
        let name = "sheet \(sheet) \(side.rawValue)"
        guard let prepared else {
            return Entry(sheet: sheet, side: side, file: file, resolution: resolution, blank: false,
                         record: ["sheet": .integer(Int64(sheet)), "side": .string(side.rawValue), "error": .string("unreadable")])
        }
        let result = processor.finish(prepared, other: other)
        for detail in result.details { console.detail("\(name): \(detail)") }
        let g = result.geometry
        console.detail("\(name): " + String(format: "%+.2f° from %@", g.angle, g.angleSource)
            + ", \(result.page.width) x \(result.page.height)" + (g.snapped.map { " (\($0))" } ?? "")
            + String(format: ", feed scale %.4f", g.feedScale)
            + (result.rotation != 0 ? ", turned \(result.rotation)°" : "")
            + String(format: ", ink %.5f in %d marks", result.inkFraction, result.ink.marks)
            + (result.ink.showThrough > 0 ? ", \(result.ink.showThrough) show-through" : "")
            + (result.ink.holes > 0 ? ", \(result.ink.holes) holes" : "")
            + String(format: ", faint %.4f", result.ink.faint))
        if let multifeed = result.multifeed {
            console.warning("\(name) may be two sheets fed together (\(multifeed)); the page is kept")
        }
        if let turned = g.turnedInFeed {
            let first = lock.withLock { turnedWarned.insert(sheet).inserted }
            let note = "\(name) turned while it was fed (\(turned)), so part of the page may come out crooked; scan it again"
            if first { console.warning(note) } else { console.detail(note) }
        }
        // Light columns that show as a line on plain paper; the processor
        // gives fainter ones as a detail.
        if let streaks = result.streaks, streaks.lightIsVisible, let note = streaks.lightNote {
            let first = lock.withLock { lightColumnsWarned.insert(side).inserted }
            if first { console.warning("\(name): \(note)") } else { console.detail("\(name): \(note)") }
        }

        var output = file
        // The file that holds the page as processed: the raw one when
        // processing changed nothing.
        var written = result.unchanged
        if !result.unchanged {
            let directory = folder.appending(path: Self.folderName)
            output = directory.appending(path: file.lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Self.writePPM(result.page, to: output)
                written = true
            } catch {
                console.warning("\(name): cannot write the processed page (\(error.localizedDescription)); saved as scanned")
                output = file
            }
        }
        var record: [String: TOMLValue] = [
            "sheet": .integer(Int64(sheet)),
            "side": .string(side.rawValue),
            "angle_deg": .float(round(g.angle * 1000) / 1000),
            "angle_source": .string(g.angleSource),
            "shear_deg": .float(processor.calibration.shear(side)),
            "feed_scale": .float(round(g.feedScale * 100000) / 100000),
            "width": .integer(Int64(result.page.width)),
            "height": .integer(Int64(result.page.height)),
            "rotation": .integer(Int64(result.rotation)),
            "ink": .float(round(result.inkFraction * 1_000_000) / 1_000_000),
            "ink_marks": .integer(Int64(result.ink.marks)),
            "show_through_marks": .integer(Int64(result.ink.showThrough)),
            "holes": .integer(Int64(result.ink.holes)),
            "faint": .float(round(result.ink.faint * 100000) / 100000),
            "blank": .bool(result.blank),
        ]
        if let snapped = g.snapped { record["snapped"] = .string(snapped) }
        if let measured = g.measured {
            record["measured_width_mm"] = .float((measured.width * 10).rounded() / 10)
            record["measured_length_mm"] = .float((measured.length * 10).rounded() / 10)
        }
        if let multifeed = result.multifeed { record["multifeed"] = .string(multifeed) }
        if let turned = result.geometry.turnedInFeed { record["turned_in_feed"] = .string(turned) }
        if let band = result.band {
            record["band"] = .string(band.method.rawValue)
            record["band_gain"] = .float((band.maxGain * 1000).rounded() / 1000)
            record["band_coverage"] = .float((band.coverage * 100).rounded() / 100)
            if band.guarded > 0 { record["band_guarded"] = .integer(Int64(band.guarded)) }
        }
        if let mode = result.mode {
            record["mode"] = .string(mode.mode.rawValue)
            record["mode_reason"] = .string(mode.reason)
            record["color_share"] = .float((mode.color * 1_000_000).rounded() / 1_000_000)
            record["gray_share"] = .float((mode.gray * 100_000).rounded() / 100_000)
        }
        if let bleed = result.bleedThrough {
            record["bleed_through_marks"] = .integer(Int64(bleed.marks))
            record["bleed_through_share"] = .float((bleed.fraction * 100_000).rounded() / 100_000)
        }
        if let dust = result.dust {
            record["dust_specks"] = .integer(Int64(dust.specks))
        }
        if let contrast = result.textContrast {
            record["text_contrast_darkened"] = .float((contrast.darkened * 10_000).rounded() / 10_000)
        }
        if let faint = result.faintMarks {
            record["faint_marks"] = .float((faint * 1_000_000).rounded() / 1_000_000)
        }
        if let lost = result.lost {
            record["faint_lost"] = .float((lost.fraction * 1_000_000).rounded() / 1_000_000)
            record["faint_lost_marks"] = .integer(Int64(lost.marks))
            record["faint_cleared_through_sheet"] = .integer(Int64(lost.throughSheet))
            record["faint_cleared_creases"] = .integer(Int64(lost.creases))
        }
        if let streaks = result.streaks, !streaks.columns.isEmpty || streaks.unconfirmed > 0 || streaks.wide > 0 {
            record["streak_columns"] = .array(streaks.columns.map { .integer(Int64($0)) })
            if streaks.unconfirmed > 0 { record["streak_backing_only"] = .integer(Int64(streaks.unconfirmed)) }
            if streaks.wide > 0 { record["streaks_wide"] = .integer(Int64(streaks.wide)) }
        }
        if let cleanup = result.cleanup, result.page.kind == .mono {
            record["specks"] = .integer(Int64(cleanup.specks))
            record["border_marks"] = .integer(Int64(cleanup.borders))
        }
        if let background = result.background {
            record["background"] = .string(background.decision.rawValue)
            record["background_reason"] = .string(background.reason)
            if let paper = background.paper {
                record["paper_rgb"] = .array([paper.0, paper.1, paper.2].map { .integer(Int64($0.rounded())) })
            }
            record["paper_coverage"] = .float((background.coverage * 100).rounded() / 100)
            if let noise = background.noise, let white = background.whitePoint {
                record["paper_noise"] = .array([noise.0, noise.1, noise.2].map { .float(($0 * 100).rounded() / 100) })
                record["white_point"] = .array([white.0, white.1, white.2].map { .float(($0 * 1000).rounded() / 1000) })
            }
        }
        // A page past `ocr.pages` already, counting only the earlier
        // sheets processed so far, needs no text (see `startDueTexts`).
        let pastLimit = lock.withLock {
            if !result.blank { inkedPages[sheet, default: 0] += 1 }
            return inkedPages.reduce(0) { $0 + ($1.key < sheet ? $1.value : 0) } >= recognition?.limit ?? .max
        }
        if let recognition, !result.blank, !pastLimit {
            let key = file.deletingPathExtension().lastPathComponent
            if recognition.settings.refine == .math {
                // The formulas are read from the gray page, at the size of
                // the page the text is recognized on.
                let gray = result.tones.kind == .rgb ? result.tones.toGray() : result.tones
                let directory = folder.appending(path: MathRefinement.folderName)
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Self.writePPM(gray, to: MathRefinement.grayURL(directory, key: key))
                } catch {
                    console.detail("\(name): cannot keep the gray page for math (\(error.localizedDescription))")
                }
            }
            let operation = textOperation(written ? .file(output, resolution: resolution) : .page(result.page), key: key,
                                          name: name, recognition: recognition)
            lock.withLock { pendingTexts.append((sheet, key, operation)) }
            startDueTexts()
        }
        return Entry(sheet: sheet, side: side, file: output, resolution: resolution, blank: result.blank,
                     faint: result.faintMarks.flatMap { $0 > ColorMode.lostLimit ? $0 : nil }, record: record,
                     notes: result.notes.map { "\(name): \($0)" })
    }

    /// Where recognition finds a page when its turn comes.
    enum PageSource: Sendable {
        /// The file the page was written to, read only then: pages waiting
        /// for recognition take no memory, however far it falls behind.
        case file(URL, resolution: Int)
        /// The page itself, when it could not be written.
        case page(RasterPage)

        func load() throws -> RasterPage {
            switch self {
            case let .file(url, resolution): try RasterPage.readPPM(url, resolution: resolution)
            case let .page(page): page
            }
        }
    }

    /// Starts the recognitions whose sheets come after only processed
    /// sheets. The first `ocr.pages` pages of the document get text, and
    /// blank pages may be left out at the save, so a page is recognized
    /// when fewer pages of the earlier sheets than that are not blank. (The
    /// other side of its own sheet is not counted, since it may come after
    /// it in the document.)
    private func startDueTexts() {
        let limit = recognition?.limit ?? .max
        let due: [Operation] = lock.withLock {
            var due: [Operation] = []
            pendingTexts.removeAll { pending in
                guard submitted.allSatisfy({ $0 >= pending.sheet || finishedSheets.contains($0) }) else { return false }
                if inkedPages.reduce(0, { $0 + ($1.key < pending.sheet ? $1.value : 0) }) < limit {
                    textOperationsByKey[pending.key] = pending.operation
                    due.append(pending.operation)
                }
                return true
            }
            return due
        }
        for operation in due { textOperations.addOperation(operation) }
    }

    private func textOperation(_ source: PageSource, key: String, name: String, recognition: Recognition) -> Operation {
        BlockOperation { [self] in
            defer {
                // A finished operation keeps its block, and with it what
                // the block holds: it is let go once done.
                lock.withLock { textOperationsByKey[key] = nil }
                changed()
            }
            do {
                let recognizer = recognition.recognizer, languages = recognition.languages
                let text: PageText
                let again = "to add it: scansnap --reprocess \(ScanSnapCommand.shellQuoted(folder.path))"
                switch recognition.bound.blocking({ try recognizer.recognize(try source.load(), languages: languages) }) {
                case let .done(result):
                    text = try result.get()
                case .timedOut:
                    lock.withLock { textMissing = true }
                    console.warning("\(name): \(recognition.bound.timedOutMessage), the page has no text layer; \(again)")
                    return
                case .skipped:
                    lock.withLock { textMissing = true }
                    console.warning("\(name): no text, since text recognition stopped answering on an earlier page; \(again)")
                    return
                }
                lock.withLock { texts[key] = text }
                let directory = folder.appending(path: Self.textFolderName)
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if (try? text.json().write(to: directory.appending(path: key + ".json"))) == nil {
                    console.detail("\(name): cannot keep the recognized text in the session folder")
                }
                let words = text.lines.reduce(0) { $0 + $1.words.count }
                console.detail("\(name): text, \(text.lines.count) lines, \(words) words")
            } catch {
                lock.withLock { textMissing = true }
                console.warning("\(name): text recognition failed (\(error)); the page has no text layer")
            }
        }
    }

    /// Whether recognition failed on a page that should have had text.
    var isTextMissing: Bool { lock.withLock { textMissing } }

    /// The recognized text of `entries` (as `finish` returns them), once
    /// recognition is done: the first `ocr.pages` pages have text where it
    /// was found, the others nil.
    func texts(for entries: [Entry]) async -> [PageText?] {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let operations = textOperations
            DispatchQueue.global(qos: .userInitiated).async {
                operations.waitUntilAllOperationsAreFinished()
                done.resume()
            }
        }
        let limit = recognition?.limit ?? .max
        let known = lock.withLock { texts }
        return entries.enumerated().map { index, entry in
            index < limit ? known[entry.file.deletingPathExtension().lastPathComponent] : nil
        }
    }

    /// What was measured and done, per side; rewritten on every run, while
    /// session.toml keeps the acquisition.
    private func writeRecord(_ entries: [Entry]) {
        var lines = ["# Written by the page processing; replaced by every --reprocess.",
                     "scansnap = \(TOMLValue.string(ScanSnapCommand.fullVersion).tomlLiteral)", "",
                     "[calibration]",
                     "shear_front_deg = \(TOMLValue.float(processor.calibration.shearFront).tomlLiteral)",
                     "shear_back_deg = \(TOMLValue.float(processor.calibration.shearBack).tomlLiteral)"]
        if let scale = processor.calibration.feedScale { lines.append("feed_scale = \(TOMLValue.float(scale).tomlLiteral)") }
        lines.append("cross_scale = \(TOMLValue.float(processor.calibration.crossScale).tomlLiteral)")
        let order = ["sheet", "side", "angle_deg", "angle_source", "shear_deg", "feed_scale", "measured_width_mm",
                     "measured_length_mm", "snapped", "multifeed", "turned_in_feed", "band", "band_gain", "band_coverage", "band_guarded",
                     "mode", "mode_reason", "color_share", "gray_share", "faint_marks", "faint_lost", "faint_lost_marks", "faint_cleared_through_sheet", "faint_cleared_creases", "specks", "border_marks", "streak_columns", "streak_backing_only", "streaks_wide", "background", "background_reason", "paper_rgb", "paper_coverage", "paper_noise", "white_point", "width", "height",
                     "rotation", "ink", "ink_marks", "show_through_marks", "holes", "faint", "blank", "left_out"]
        for entry in entries {
            lines += ["", "[[side]]"]
            let keys = order.filter { entry.record[$0] != nil } + entry.record.keys.filter { !order.contains($0) }.sorted()
            for key in keys { lines.append("\(key) = \(entry.record[key]!.tomlLiteral)") }
        }
        try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: "processing.toml"))
    }

    /// Removes the processed pages, once saved.
    static func removeProcessed(in folder: URL) {
        try? FileManager.default.removeItem(at: folder.appending(path: folderName))
    }

    /// P6 for color, P5 for gray, P4 for black and white (where a set bit
    /// is black, the opposite of a mono RasterPage).
    static func writePPM(_ page: RasterPage, to url: URL) throws {
        var data: Data
        switch page.kind {
        case .rgb, .gray:
            data = Data("\(page.kind == .rgb ? "P6" : "P5")\n\(page.width) \(page.height)\n255\n".utf8)
            data.append(contentsOf: page.pixels)
        case .mono:
            data = Data("P4\n\(page.width) \(page.height)\n".utf8)
            data.append(contentsOf: page.pixels.map { ~$0 })
        }
        try data.write(to: url)
    }
}
