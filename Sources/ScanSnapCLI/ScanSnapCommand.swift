// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import ArgumentParser
import Foundation
import ScanSnapCore
import ScanSnapFirmware
import ScanSnapImaging
import ScanSnapMac

/// The `scansnap` command line.
public struct ScanSnapCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "scansnap",
        abstract: "Scan from a ScanSnap S1300 into a PDF or image files.",
        discussion: """
        One run is one session. Load paper and press the Scan button; pages are \
        appended until Enter saves the document. Status goes to stderr, the paths \
        of the files written go to stdout.

        Settings come from the built-in defaults, then the profile \
        (~/.config/scansnap/default.toml, or profiles/NAME.toml with --profile), \
        then the command line: --raw first, then each --set in order, then the \
        other options.
        """,
        version: "scansnap \(fullVersion), \(firmwareDescription)"
    )

    public static let version = "0.1.0"

    /// The version with the commit of the build: "0.1.0 (abc1234)", or
    /// "0.1.0" for a build without one.
    static var fullVersion: String { BuildInfo.version(version, commit: BuildInfo.commit) }

    /// The command line of this run, for the log.
    static var commandLine: String {
        (["scansnap"] + CommandLine.arguments.dropFirst().map { shellQuoted($0) }).joined(separator: " ")
    }

    /// Where the firmware comes from in this build, so that a build without
    /// it is obvious before the scanner complains.
    static var firmwareDescription: String {
        if EmbeddedFirmware.fileData != nil { return "firmware built in" }
        let path = Firmware.defaultURL.path
        return FileManager.default.fileExists(atPath: path)
            ? "firmware loaded from \(path)"
            : "no firmware: put 1300_0C26.nal at \(path) or run make firmware"
    }

    enum SidesFlag: String, EnumerableFlag {
        case duplex, simplex
        static func help(for value: Self) -> ArgumentHelp? {
            value == .duplex ? "Scan both sides (scan.sides)." : "Scan the front only (scan.sides)."
        }
    }

    enum ModeFlag: String, EnumerableFlag {
        case color, gray, mono, autoColor
        static func help(for value: Self) -> ArgumentHelp? {
            value == .autoColor ? "Pick color, gray, or mono per page (image.mode)." : "Set image.mode to \(value.rawValue)."
        }
        var mode: String { self == .autoColor ? "auto" : rawValue }
    }

    enum BlankFlag: String, EnumerableFlag {
        case autoBlank, keepBlank, dropBlank
        static func help(for value: Self) -> ArgumentHelp? {
            switch value {
            case .autoBlank: "Drop the blank backs of a single-sided stack, keep a double-sided one whole (page.blank)."
            case .keepBlank: "Keep blank pages (page.blank)."
            case .dropBlank: "Drop every blank page (page.blank)."
            }
        }
        var value: String { ["autoBlank": "auto", "keepBlank": "keep", "dropBlank": "drop"][rawValue]! }
    }

    @Option(name: [.short, .long], help: ArgumentHelp("Profile name, or a path to a TOML file. The last one counts.", valueName: "name"),
            completion: .custom { _, _, _ in Completions.profileNames() })
    var profile: [String] = []

    @Flag(exclusivity: .chooseLast)
    var sides: SidesFlag?

    @Option(name: [.short, .long], help: ArgumentHelp("150, 200, 300, or 600 (scan.resolution).", valueName: "dpi"))
    var resolution: Int?

    @Flag(exclusivity: .chooseLast)
    var mode: ModeFlag?

    @Option(help: ArgumentHelp("auto, a size name, or \"WIDTH x HEIGHT\" (page.size).", valueName: "size"),
            completion: .custom { _, _, _ in Completions.sizeNames() })
    var paper: String?

    @Option(help: ArgumentHelp("auto, 0, 90, 180, or 270 (page.rotate).", valueName: "value"))
    var rotate: String?

    @Flag(exclusivity: .chooseLast)
    var blank: BlankFlag?

    @Flag(help: "Turn off all page geometry and tone processing except the color mode.")
    var raw = false

    @Flag(inversion: .prefixedNo, exclusivity: .chooseLast, help: "Add a text layer with Vision OCR (ocr.enabled).")
    var ocr: Bool?

    @Option(help: ArgumentHelp("OCR languages: auto, or BCP 47 tags separated by commas (ocr.languages).", valueName: "tag[,tag]"))
    var lang: String?

    @Option(name: [.short, .long], help: ArgumentHelp("pdf, jpeg, tiff, or png (output.format).", valueName: "format"))
    var format: String?

    @Option(name: [.short, .long], help: ArgumentHelp("Where files are saved (output.directory).", valueName: "dir"))
    var directory: String?

    @Option(name: [.short, .customLong("name")], help: ArgumentHelp("File name template (name.template).", valueName: "template"))
    var nameTemplate: String?

    @Flag(help: "Open the result in its default application (output.open).")
    var open = false

    @Option(name: [.short, .customLong("set")], help: ArgumentHelp("Set any profile key; the value is read as TOML. Repeatable.", valueName: "section.key=value"))
    var set: [String] = []

    @Flag(help: "Scan what is in the chute now, without the button, save, and exit.")
    var once = false

    @Option(help: ArgumentHelp("Process and save a session folder again.", valueName: "dir"))
    var reprocess: String?

    @Flag(help: "With --reprocess: save the readable pages when a raw page is missing or damaged.")
    var skipDamaged = false

    @Flag(help: "Exit with status 3 if the scanner is not connected, instead of waiting.")
    var noWait = false

    @Flag(help: "Print the resolved settings as TOML, with the source of each value, and exit.")
    var showConfig = false

    @Flag(help: "List the profiles and their descriptions, and exit.")
    var listProfiles = false

    @Flag(help: "List the size names with their sizes and where each comes from, and exit.")
    var listSizes = false

    @Flag(name: [.short, .long], help: "Print only warnings and errors.")
    var quiet = false

    @Flag(name: [.short, .long], help: "Print protocol and processing details.")
    var verbose = false

    @Argument(help: ArgumentHelp("Output file, relative to the current directory. Its extension selects the format.", valueName: "output"))
    var output: String?

    public init() {}

    public func validate() throws {
        let listings = [("--show-config", showConfig), ("--list-profiles", listProfiles), ("--list-sizes", listSizes)]
            .filter(\.1).map(\.0)
        if listings.count > 1 {
            throw ValidationError("\(listings.dropLast().joined(separator: ", ")) and \(listings.last!) cannot be combined.")
        }
        if once && reprocess != nil {
            throw ValidationError("--once and --reprocess cannot be combined.")
        }
        if skipDamaged && reprocess == nil {
            throw ValidationError("--skip-damaged needs --reprocess.")
        }
        if quiet && verbose {
            throw ValidationError("-q and -v cannot be combined.")
        }
    }

    /// The command-line settings in the order they apply. A size name may
    /// be one of `sizes`.
    func overrides(sizes: PaperSizes) throws(SettingsError) -> [Override] {
        var result: [Override] = []
        if raw { result += Override.raw }
        for argument in set {
            result.append(try Override.parseSet(argument, sizes: sizes))
        }
        if let output, format == nil, let f = OutputName.format(of: output) {
            result.append(Override(path: "output.format", value: .string(f.rawValue), option: "OUTPUT"))
        }
        if let sides {
            result.append(Override(path: "scan.sides", value: .string(sides == .duplex ? "duplex" : "front"), option: "--\(sides.rawValue)"))
        }
        if let resolution {
            result.append(Override(path: "scan.resolution", value: .integer(Int64(resolution)), option: "--resolution"))
        }
        if let mode {
            result.append(Override(path: "image.mode", value: .string(mode.mode), option: mode == .autoColor ? "--auto-color" : "--\(mode.rawValue)"))
        }
        if let paper {
            result.append(Override(path: "page.size", value: .string(paper), option: "--paper"))
        }
        if let rotate {
            let value: TOMLValue = Int64(rotate).map { .integer($0) } ?? .string(rotate)
            result.append(Override(path: "page.rotate", value: value, option: "--rotate"))
        }
        if let blank {
            result.append(Override(path: "page.blank", value: .string(blank.value), option: "--\(blank.value)-blank"))
        }
        if let ocr {
            result.append(Override(path: "ocr.enabled", value: .bool(ocr), option: ocr ? "--ocr" : "--no-ocr"))
        }
        if let lang {
            let value: TOMLValue = lang == "auto"
                ? .string("auto")
                : .array(lang.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) })
            result.append(Override(path: "ocr.languages", value: value, option: "--lang"))
        }
        if let format {
            let normalized = Settings.Format(fileExtension: format)?.rawValue ?? format
            result.append(Override(path: "output.format", value: .string(normalized), option: "--format"))
        }
        if let directory {
            result.append(Override(path: "output.directory", value: .string(directory), option: "--directory"))
        }
        if let nameTemplate {
            result.append(Override(path: "name.template", value: .string(nameTemplate), option: "--name"))
        }
        if open {
            result.append(Override(path: "output.open", value: .bool(true), option: "--open"))
        }
        return result
    }

    /// Built-in defaults, the profile, and the command line, resolved, with
    /// the size names of `store`.
    func resolveSettings(store: ProfileStore) throws(SettingsError) -> ResolvedSettings {
        let profile = try store.load(selector: profile.last)
        return try ResolvedSettings.resolve(profile: profile, overrides: overrides(sizes: store.sizes), sizes: store.sizes)
    }

    public mutating func run() async throws {
        try await run(configDirectory: ProfileStore.defaultConfigDirectory)
    }

    /// The run, with the configuration (profiles, names.toml, sizes.toml,
    /// calibration) from `configDirectory`.
    mutating func run(configDirectory: URL, sessionRoot: URL = SessionFolder.defaultRoot,
                      messages: any TextSink = StandardError.shared) async throws {
        let store = ProfileStore(
            configDirectory: configDirectory,
            workingDirectory: URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        )
        guard let resolved = try execute(store: store, stdout: StandardOutput.shared) else { return }
        let console = Console(level: quiet ? .quiet : verbose ? .verbose : .normal, sink: messages)
        // The session folder's log.txt gets every message, with how the run
        // ended.
        do {
            try await scan(store: store, resolved: resolved, console: console, root: sessionRoot)
            console.logEnd(status: ExitStatus.saved.rawValue, message: nil)
        } catch let error as ExitError {
            console.logEnd(status: error.status.rawValue, message: error.message)
            throw error
        } catch {
            console.logEnd(status: ExitStatus.error.rawValue, message: "\(error)")
            throw error
        }
    }

    private mutating func scan(store: ProfileStore, resolved: ResolvedSettings, console: Console, root: URL) async throws {
        let settings = resolved.settings

        let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        var finisher = Finisher(settings: settings, output: output, formatIsFixed: format != nil,
                                workingDirectory: cwd, encoder: ImageIOEncoder())
        finisher.opener = { FileOpener.open($0) }
        let calibration: GeometryCalibration
        do {
            calibration = try GeometryCalibration.load(GeometryCalibration.url(configDirectory: store.configDirectory))
        } catch {
            throw ExitError(.usage, error.message)
        }
        let orientation = BoundedOrientation(base: VisionOrientation(),
                                             bound: ServiceBound("orientation by text", seconds: ServiceBound.orientationSeconds),
                                             console: console)
        finisher.processor = PageProcessor(page: settings.page, calibration: calibration, orientation: orientation,
                                           multifeedTolerance: settings.scan.multifeed == .length ? settings.scan.multifeedTolerance : nil,
                                           image: settings.image)
        if settings.ocr.enabled {
            let recognizer = VisionTextRecognizer()
            finisher.recognition = ProcessingQueue.Recognition(recognizer: recognizer, settings: settings.ocr)
            // Vision prepares its model on the first use of a new executable,
            // which takes long: here it happens while the scanner warms up.
            Thread.detachNewThread { recognizer.warmUp() }
            if settings.ocr.refine == .math {
                if let reason = FoundationModelsMathReader.unavailability {
                    finisher.mathUnavailable = reason
                } else {
                    let words = WordList()
                    finisher.mathRefinement = MathRefinement(
                        reader: BoundedMathReader(base: FoundationModelsMathReader(),
                                                  bound: ServiceBound("the system language model", seconds: ServiceBound.mathSeconds)),
                        isWord: { words.contains($0) })
                }
            }
        }

        try finisher.checkDestination()
        if output == nil {
            // The extractor needs the text; without recognition or with
            // name.extract off, the folder still gives the form.
            var extractor: (any NameExtractor)?
            var unavailable: String?
            if settings.name.extract && settings.ocr.enabled {
                if let reason = FoundationModelsExtractor.unavailability {
                    unavailable = reason
                } else {
                    let model = FoundationModelsExtractor()
                    extractor = model
                    Thread.detachNewThread { model.prewarm() }
                }
            }
            // Rules read the recognized text, and a template given for this
            // run (--name) outranks them.
            let templateGiven = if case .commandLine = resolved.entries["name.template"]?.source { true } else { false }
            let rules = settings.ocr.enabled && !templateGiven ? try Self.loadRules(store: store) : NameRules()
            // So does it over the names in the folder: a folder's series or
            // its form would otherwise come first.
            var naming = settings
            if templateGiven { naming.name.follow = false }
            finisher.naming = Naming(settings: naming, directory: SaveTarget.outputDirectory(settings, workingDirectory: cwd),
                                     extractor: extractor, unavailable: unavailable, rules: rules,
                                     isWord: { WordList.english.contains($0) }, console: console)
        }

        if let reprocess {
            let url: URL
            switch try Self.reprocessSource(reprocess, root: root, encoder: finisher.encoder) {
            case let .folder(folder):
                url = folder
            case let .file(file, folder):
                url = folder
                // The new output goes next to the file, under its name.
                if output == nil { finisher.output = file.path }
            }
            // Held until the run ends, so that no other run's cleanup
            // removes the folder while its pages are read.
            let hold = SessionFolder.Hold(url)
            defer { withExtendedLifetime(hold) {} }
            console.attachLog(url.appending(path: SessionLog.fileName),
                              header: "--reprocess by scansnap \(Self.fullVersion): \(Self.commandLine)")
            Self.removeExpiredSessions(settings: settings, root: root, keeping: url, console: console)
            let record: SessionRecord
            do {
                record = try SessionRecord.read(url, skippingDamaged: skipDamaged)
            } catch where error.damagedPage {
                throw ExitError(.error, "\(error.message); nothing saved. To save the other pages: "
                    + "scansnap --reprocess \(Self.shellQuoted(url.path)) --skip-damaged")
            } catch {
                throw ExitError(.error, error.message)
            }
            for damage in record.damaged {
                console.warning("skipped sheet \(damage.page.sheet) \(damage.page.side.rawValue): "
                    + "\(damage.page.file.lastPathComponent) \(damage.reason)")
            }
            guard !record.pages.isEmpty else {
                throw ExitError(.error, "\(url.path) holds no pages, nothing saved")
            }
            // The name proposed before is proposed again, unless the
            // command line asks for another form of name.
            let nameKeys = ["name.template", "name.fallback", "name.follow", "name.extract"]
            if !nameKeys.contains(where: { if case .commandLine = resolved.entries[$0]?.source { true } else { false } }) {
                finisher.naming?.useRecorded(in: record.url)
            }
            let pages = try await Self.processedPages(record, queue: nil, finisher: finisher, console: console)
            // Ctrl+C cancels the save; SIGTERM and SIGHUP let it end.
            let cancel = SaveCancel(armed: true)
            let signals = SaveSignals(cancel)
            signals.install()
            defer { signals.remove() }
            do {
                try await Self.save(pages, folder: record.url, typed: nil, scanDate: record.scanDate, finisher: finisher,
                                    console: console, stdout: StandardOutput.shared, cancelled: cancel.check)
            } catch {
                throw Self.failure(error, folder: record.url)
            }
            return
        }

        Self.removeExpiredSessions(settings: settings, root: root, keeping: nil, console: console)
        console.detail("scansnap \(Self.fullVersion), \(Self.firmwareDescription)")
        var options = Session.Options()
        options.noWait = noWait
        options.once = once
        options.folderRoot = root
        options.proposal = { [finisher] pages, date in finisher.proposal(pages: pages, scanDate: date) }
        options.editableProposal = { [finisher] pages, date in finisher.editableProposal(pages: pages, scanDate: date) }
        options.processor = finisher.processor
        options.recognition = finisher.recognition
        options.naming = finisher.naming
        let session = Session(settings: settings, console: console, options: options, settingsTOML: resolved.renderTOML())
        defer {
            session.detachTerminal()
            session.releaseFolder()
        }
        let outcome = try await session.run()
        try await Self.conclude(session: session, outcome: outcome, finisher: finisher, console: console,
                                stdout: StandardOutput.shared)
    }

    /// Reports how a session ended, saves its pages when it finished, and
    /// turns the outcome into the exit status.
    static func conclude(session: Session, outcome: SessionMachine.Outcome, finisher: Finisher,
                         console: Console, stdout: some TextSink) async throws {
        let writeErrors = session.closeFolder()
        for error in writeErrors { console.warning("could not write \(error)") }
        let files = session.pageFiles
        switch outcome {
        case let .finished(name):
            guard let folder = session.folder, !files.isEmpty else {
                throw ExitError(.error, "no pages scanned, nothing saved")
            }
            // A document without a page it should have is worse than none.
            // The session lists only the pages written whole, so
            // --reprocess saves those.
            guard writeErrors.isEmpty else {
                throw ExitError(.error, "a raw page could not be written, nothing saved. The pages written are in "
                    + "\(folder.url.path); to save them: scansnap --reprocess \(shellQuoted(folder.url.path))")
            }
            let record: SessionRecord
            do {
                record = try SessionRecord.read(folder.url)
            } catch {
                throw ExitError(.error, "\(error.message); the raw pages are in \(folder.url.path)")
            }
            // From here until the files are in place, Ctrl+C cancels the
            // save; SIGTERM and SIGHUP let it end.
            let cancel = session.saveCancel
            cancel.arm()
            defer { cancel.disarm() }
            let pages = try await processedPages(record, queue: session.processing, finisher: finisher, console: console)
            if cancel.isCancelled {
                throw failure(Saver.SaveError(message: "cancelled", kind: .cancelled), folder: folder.url)
            }
            var typed = name
            while true {
                do throws(Saver.SaveError) {
                    try await save(pages, folder: folder.url, typed: typed, scanDate: session.scanDate ?? record.scanDate,
                                   finisher: finisher, console: console, stdout: stdout, cancelled: cancel.check)
                    return
                } catch where error.kind != .source && error.kind != .cancelled && session.canAsk {
                    // Another name may work: ask again, with the pages safe in
                    // the session folder.
                    console.warning(error.message)
                    switch await session.ask(SessionMachine.savePrompt, fill: typed) {
                    case let .line(text):
                        let trimmed = text.trimmingCharacters(in: .whitespaces)
                        typed = trimmed.isEmpty ? name : trimmed
                        cancel.reset()
                    case .interrupt:
                        throw ExitError(.cancelled, "cancelled, nothing saved. The \(files.count) raw pages are in \(folder.url.path); "
                            + "to save them: scansnap --reprocess \(shellQuoted(folder.url.path))")
                    case .endOfInput:
                        throw failure(error, folder: folder.url)
                    }
                } catch {
                    throw failure(error, folder: folder.url)
                }
            }
        case .cancelled:
            guard let folder = session.folder else {
                throw ExitError(.cancelled, "cancelled, nothing saved")
            }
            throw ExitError(.cancelled, "cancelled, nothing saved. The \(files.count) raw pages are in \(folder.url.path); "
                + "to save them: scansnap --reprocess \(shellQuoted(folder.url.path))")
        case let .failed(message):
            if let folder = session.folder {
                console.status("the \(files.count) raw pages read so far are in \(folder.url.path); "
                    + "to save them: scansnap --reprocess \(shellQuoted(folder.url.path))")
            }
            throw ExitError(.error, message)
        }
    }

    /// A save that cannot be retried here: exit 1, with the way back. A
    /// cancelled save exits 130.
    static func failure(_ error: Saver.SaveError, folder: URL) -> ExitError {
        let back = "The raw pages are in \(folder.path); to save them: scansnap --reprocess \(shellQuoted(folder.path))"
        guard error.kind == .cancelled else { return ExitError(.error, "\(error.message). " + back) }
        let left = error.leftovers.isEmpty ? "" : " (could not remove \(error.leftovers.map(\.path).joined(separator: ", ")))"
        return ExitError(.cancelled, "cancelled, nothing saved\(left). " + back)
    }

    /// The pages to save, in reading order, and where their text comes
    /// from.
    struct Pages: Sendable {
        var files: [(url: URL, resolution: Int)]
        var queue: ProcessingQueue?
        var entries: [ProcessingQueue.Entry] = []
        var count: Int { files.count }
    }

    /// The pages to save, in reading order: processed (waiting for the
    /// session's background queue, or processing them now for
    /// `--reprocess`), or as scanned when there is no processor.
    static func processedPages(_ record: SessionRecord, queue: ProcessingQueue?, finisher: Finisher,
                               console: Console) async throws -> Pages {
        guard let processor = finisher.processor else {
            return Pages(files: record.pages.map { (url: $0.file, resolution: $0.resolution) })
        }
        let queue = queue ?? {
            let queue = ProcessingQueue(processor: processor, folder: record.url, console: console,
                                        recognition: finisher.recognition)
            queue.submit(record)
            return queue
        }()
        let scan = finisher.settings.scan
        let entries = await queue.finish(order: scan.duplexOrder, blank: finisher.settings.page.blank, sides: scan.sides)
        guard !entries.isEmpty else {
            throw ExitError(.error, "every page is blank, nothing saved (--keep-blank keeps blank pages). "
                + "The raw pages are in \(record.url.path)")
        }
        return Pages(files: entries.map { (url: $0.file, resolution: $0.resolution) }, queue: queue, entries: entries)
    }

    /// Saves the pages, prints the files to stdout, adds the recognized
    /// text, removes the processed pages, and removes the session folder
    /// when `output.keep_raw` is "never". The files are saved before the
    /// text is waited for, and a failure to add it leaves them without.
    static func save(_ pages: Pages, folder: URL, typed: String?, scanDate: Date?, finisher: Finisher, console: Console,
                     stdout: some TextSink,
                     cancelled: @escaping @Sendable () -> Bool = { false }) async throws(Saver.SaveError) {
        let session = folder.lastPathComponent
        // Enter before the proposal was ready: it is worked out now and used.
        if let naming = finisher.naming {
            await naming.settle(queue: pages.queue)
            if let proposal = naming.proposal(pages: pages.count, scanDate: scanDate ?? Date()) {
                console.detail("name: \(proposal.form)")
                naming.record(proposal, in: folder)
            }
        }
        let saved = try finisher.save(pages.files, scanDate: scanDate ?? Date(), typed: typed, session: session,
                                      cancelled: cancelled)
        for file in saved.files { stdout.write(file.path + "\n") }
        SessionRecord.appendSaved(saved.files, to: folder)
        let files = saved.files.count == 1 ? "" : " in \(saved.files.count) files"
        console.status("saved \(pages.count) page\(pages.count == 1 ? "" : "s")\(files)")
        // The session folder stays where a warning says how to finish the
        // files from it.
        var complete = true
        if finisher.recognition != nil, let queue = pages.queue {
            let started = Date()
            // Ctrl+C while the text is pending keeps the saved files as they
            // are, without the text layer, and says how to add it.
            let lock = NSLock()
            let sidecar = finisher.settings.ocr.sidecar == .off ? nil : finisher.settings.ocr.sidecar.rawValue
            let interrupt = TextInterrupt(files: saved.files, lock: lock, console: console, sidecar: sidecar)
            interrupt.install()
            defer { interrupt.remove() }
            // Ctrl+C as the last file was placed: the text is not waited for.
            if cancelled() { interrupt.stop() }
            let texts = await queue.texts(for: pages.entries)
            let found = texts.compactMap { $0 }.filter { !$0.isEmpty }.count
            var added = false
            complete = !queue.isTextMissing
            do throws(Saver.SaveError) {
                let result = try finisher.addText(texts, pages: pages.files, to: saved, session: session, lock: lock)
                added = true
                if !result.failedSidecars.isEmpty { complete = false }
                if saved.plan.format == .pdf {
                    console.detail("text layer on \(found) of \(pages.count) page\(pages.count == 1 ? "" : "s")"
                        + String(format: ", %.1f s after the save", Date().timeIntervalSince(started)))
                }
                for sidecar in result.sidecars { console.status("text in \(sidecar.path)") }
                for failed in result.failedSidecars {
                    let stem = failed.url.deletingPathExtension()
                    let file = saved.files.first { $0.deletingPathExtension() == stem } ?? saved.files[0]
                    console.warning("\(failed.error.message)"
                        + (saved.plan.format == .pdf ? "; \(file.lastPathComponent) has its text layer" : "")
                        + ". To write \(failed.url.lastPathComponent): "
                        + "scansnap --reprocess \(shellQuoted(file.path)) --set output.overwrite=true")
                }
            } catch {
                complete = false
                let add = saved.files.map { "scansnap --reprocess \(shellQuoted($0.path)) --set output.overwrite=true" }
                console.warning("\(error.message); the files have no text layer. To add it: " + add.joined(separator: "; "))
            }
            if added, found > 0, finisher.settings.ocr.refine == .math,
               saved.plan.format == .pdf || finisher.settings.ocr.sidecar != .off {
                interrupt.remove()
                await Self.refineMath(texts, pages: pages, saved: saved, folder: folder, finisher: finisher, console: console)
            }
        }
        // Opened once the text layer is in, so that the viewer does not
        // show a file about to be replaced.
        if finisher.settings.output.open, let opener = finisher.opener {
            for file in opener(saved.files) { console.warning("cannot open \(file.path)") }
        }
        ProcessingQueue.removeProcessed(in: folder)
        MathRefinement.removeGrayPages(in: folder)
        if finisher.settings.output.keepRaw == .never {
            if complete {
                try? FileManager.default.removeItem(at: folder)
            } else {
                console.status("the session folder stays for the text: \(folder.path)")
            }
        }
    }

    /// `ocr.refine = "math"` on saved files that have Vision's text layer:
    /// the refined layer replaces it in one step at the end, and Ctrl+C
    /// before that keeps the files as they are.
    static func refineMath(_ texts: [PageText?], pages: Pages, saved: Finisher.Saved, folder: URL, finisher: Finisher,
                           console: Console) async {
        if let reason = finisher.mathUnavailable {
            console.status("math not refined: \(reason); the text layer is Vision's")
            return
        }
        guard let refinement = finisher.mathRefinement else { return }
        let session = folder.lastPathComponent
        let lock = NSLock()
        let interrupt = TextInterrupt(files: saved.files, lock: lock, console: console, refining: true)
        interrupt.install()
        defer { interrupt.remove() }
        let started = Date()
        let outcome = await refinement.refine(texts, keys: pages.entries.map { $0.file.deletingPathExtension().lastPathComponent },
                                              resolutions: pages.entries.map(\.resolution), folder: folder, console: console)
        let regions = outcome.read + outcome.reused
        guard regions > 0 else {
            console.status("math: no formulas found")
            return
        }
        if outcome.written > 0 {
            do throws(Saver.SaveError) {
                _ = try finisher.addText(outcome.texts, pages: pages.files, to: saved, session: session, lock: lock)
            } catch {
                console.warning("\(error.message); the text layer stays as Vision read it")
                return
            }
        }
        console.status("math: \(outcome.written) of \(regions) region\(regions == 1 ? "" : "s") refined"
            + (outcome.reused > 0 ? " (\(outcome.reused) from the session's record)" : "")
            + String(format: ", %.0f s", Date().timeIntervalSince(started)))
    }

    /// Handles Ctrl+C (and SIGTERM, SIGHUP) while the text of saved files
    /// is pending: removes the files being written, leaves the saved ones
    /// and the session folder alone, and exits as cancelled. It takes the
    /// save's lock, so no file is replaced after it has spoken.
    final class TextInterrupt: @unchecked Sendable {
        let files: [URL]
        let lock: NSLock
        let console: Console
        /// The files have Vision's text layer, and `ocr.refine` is at work.
        let refining: Bool
        /// The extension of the text sidecars, when there are any.
        let sidecar: String?
        private var sources: [any DispatchSourceSignal] = []
        private var previous: [Int32: sig_t?] = [:]

        init(files: [URL], lock: NSLock, console: Console, refining: Bool = false, sidecar: String? = nil) {
            self.files = files
            self.lock = lock
            self.console = console
            self.refining = refining
            self.sidecar = sidecar
        }

        func install() {
            for number in [SIGINT, SIGTERM, SIGHUP] {
                previous[number] = signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler { [self] in stop() }
                source.resume()
                sources.append(source)
            }
        }

        func remove() {
            for source in sources { source.cancel() }
            sources = []
            for (number, handler) in previous { signal(number, handler) }
            previous = [:]
        }

        /// The message, also for tests.
        var message: String {
            let names = files.map(\.path).joined(separator: ", ")
            if refining {
                let again = files.map {
                    "scansnap --reprocess \(ScanSnapCommand.shellQuoted($0.path)) --set ocr.refine=math --set output.overwrite=true"
                }
                return "cancelled: \(names) keep\(files.count == 1 ? "s" : "") Vision's text layer; the regions read so far are "
                    + "kept in the session, to go on: " + again.joined(separator: "; ")
            }
            let add = files.map { "scansnap --reprocess \(ScanSnapCommand.shellQuoted($0.path)) --set output.overwrite=true" }
            return "cancelled: \(names) \(files.count == 1 ? "is" : "are") saved without the text layer; to add it: "
                + add.joined(separator: "; ")
        }

        /// Removes the temporary files of the text pass and exits 130; the
        /// lock keeps the pass from moving files meanwhile.
        func stop() {
            lock.lock()
            for file in files {
                try? FileManager.default.removeItem(at: Saver.temporary(for: file))
                if let sidecar {
                    try? FileManager.default.removeItem(
                        at: Saver.temporary(for: file.deletingPathExtension().appendingPathExtension(sidecar)))
                }
            }
            console.warning(message)
            Foundation.exit(ExitStatus.cancelled.rawValue)
        }
    }

    enum ReprocessSource: Equatable {
        case folder(URL)
        /// A file this tool wrote, and its session folder.
        case file(URL, folder: URL)
    }

    /// What `--reprocess` was given: a session folder, a session name, or a
    /// file this tool wrote, which names its session in its metadata.
    static func reprocessSource(_ argument: String, root: URL, encoder: any ImageEncoder) throws(ExitError) -> ReprocessSource {
        let url = sessionFolderURL(argument, root: root)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw ExitError(.error, "no session folder or file \(url.path)")
        }
        guard !isDirectory.boolValue else { return .folder(url) }
        guard let session = OutputSession.read(url, encoder: encoder) else {
            throw ExitError(.error, "\(url.path) names no scansnap session: it was not written by scansnap, "
                + "or by a version that did not record the session in its files")
        }
        let folder = root.appending(path: session, directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: folder.appending(path: "session.toml").path) else {
            throw ExitError(.error, "the raw pages of \(url.lastPathComponent) (session \(session)) are gone from \(root.path); "
                + "output.keep_raw sets how long they are kept")
        }
        return .file(url, folder: folder)
    }

    /// `--reprocess` takes a path, or the bare name of a folder in the
    /// session root.
    static func sessionFolderURL(_ argument: String, root: URL) -> URL {
        let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        let url = PathExpansion.url(for: argument, relativeTo: cwd)
        if !argument.contains("/"), !FileManager.default.fileExists(atPath: url.path) {
            return root.appending(path: argument, directoryHint: .isDirectory)
        }
        return url
    }

    /// `output.keep_raw` as a duration: remove older session folders.
    static func removeExpiredSessions(settings: Settings, root: URL, keeping: URL?, console: Console) {
        guard case let .duration(age) = settings.output.keepRaw else { return }
        let removed = SessionFolder.removeExpired(root: root, olderThan: age, keeping: keeping)
        if !removed.isEmpty {
            console.detail("removed \(removed.count) session folder(s) older than output.keep_raw")
        }
    }

    static func shellQuoted(_ path: String) -> String {
        let plain = path.allSatisfy { $0.isLetter || $0.isNumber || "/._-+~@%:,".contains($0) }
        return plain ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The modes that need no scanner. Returns the settings when a session
    /// should run, nil when the command is done.
    func execute(store: ProfileStore, stdout: some TextSink) throws -> ResolvedSettings? {
        // An error in sizes.toml stops every run, as one in names.toml does,
        // and the profiles are read with its names.
        let store = try store.loadingSizes()
        if listSizes {
            stdout.write(Self.sizeListing(store.sizes))
            return nil
        }
        if listProfiles {
            let listings = store.list()
            let width = listings.map(\.name.count).max() ?? 0
            for l in listings {
                stdout.write(l.name.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + l.description + "\n")
            }
            return nil
        }
        let resolved = try resolveSettings(store: store)
        // An error in names.toml stops every run, as one in a profile does.
        let rules = try Self.loadRules(store: store)
        if showConfig {
            stdout.write(resolved.renderTOML())
            stdout.write(Self.rulesSummary(rules, settings: resolved.settings,
                                           directory: SaveTarget.outputDirectory(resolved.settings,
                                                                                 workingDirectory: store.workingDirectory)))
            stdout.write(Self.sizesSummary(store.sizes))
            return nil
        }
        return resolved
    }

    /// The rules of names.toml in the configuration directory.
    static func loadRules(store: ProfileStore) throws(ExitError) -> NameRules {
        do {
            return try NameRules.load(NameRules.url(configDirectory: store.configDirectory))
        } catch {
            throw ExitError(.usage, error.message)
        }
    }

    /// The line `--show-config` ends with.
    static func rulesSummary(_ rules: NameRules, settings: Settings, directory: URL) -> String {
        guard !rules.rules.isEmpty else { return "# \(NameRules.fileName): no rules\n" }
        let count = "\(rules.rules.count) rule\(rules.rules.count == 1 ? "" : "s")"
        guard settings.name.rules else { return "# \(NameRules.fileName): \(count), off (name.rules = false)\n" }
        return "# \(NameRules.fileName): \(count), \(rules.applicable(to: directory).count) of them can apply to \(directory.path)\n"
    }

    /// The line `--show-config` ends with: how many sizes sizes.toml gives,
    /// and how many of them stand in place of a built-in size.
    static func sizesSummary(_ sizes: PaperSizes) -> String {
        let n = sizes.file.count
        let replaced = sizes.file.count - sizes.fileOnlyNames.count
        return "# \(PaperSizes.fileName): " + (n == 0 ? "no sizes" : "\(n) size\(n == 1 ? "" : "s")")
            + (replaced > 0 ? ", \(replaced) in place of a built-in size" : "") + "\n"
    }

    /// `--list-sizes`: one line per name, with the size in inches and in
    /// millimeters and where it comes from.
    static func sizeListing(_ sizes: PaperSizes) -> String {
        func number(_ value: Double, digits: Int) -> String {
            var text = String(format: "%.\(digits)f", value)
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            return text
        }
        let rows = sizes.entries.map { entry in
            [entry.name,
             "\(number(entry.size.width.inches, digits: 3)) x \(number(entry.size.height.inches, digits: 3)) in",
             "\(number(entry.size.width.millimeters, digits: 2)) x \(number(entry.size.height.millimeters, digits: 2)) mm",
             entry.origin.description]
        }
        let widths = (0..<3).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            (0..<3).map { row[$0].padding(toLength: widths[$0], withPad: " ", startingAt: 0) }.joined(separator: "  ")
                + "  " + row[3] + "\n"
        }.joined()
    }
}

/// Somewhere to write text, so tests can capture what goes to stdout.
public protocol TextSink {
    func write(_ text: String)
}

public final class StandardOutput: TextSink, Sendable {
    public static let shared = StandardOutput()
    public func write(_ text: String) {
        DescriptorWriter.write(text, to: STDOUT_FILENO)
    }
}

public final class StandardError: TextSink, Sendable {
    public static let shared = StandardError()
    public func write(_ text: String) {
        DescriptorWriter.write(text, to: STDERR_FILENO)
    }
}

/// Writes that cannot stop the tool. A terminal window that closes, or a
/// pipe whose reader is gone, makes every later write fail (EIO, EPIPE);
/// `FileHandle.write(_:)` raises an exception on that, which ends the
/// process before the document is saved. Here a failed write is dropped.
enum DescriptorWriter {
    static func write(_ text: String, to fd: Int32) {
        var bytes = Array(text.utf8)[...]
        while !bytes.isEmpty {
            let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                bytes = bytes.dropFirst(n)
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return
            }
        }
    }
}
