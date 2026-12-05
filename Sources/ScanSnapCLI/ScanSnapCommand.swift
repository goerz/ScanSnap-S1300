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
        then the command line, in the order typed: a later option overrides an \
        earlier one.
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

    /// The command-line settings in the order they apply: the format that
    /// OUTPUT's extension implies, then the options in the order they were
    /// typed in `arguments` (the arguments this command was parsed from),
    /// a later one overriding an earlier one. Of an option given more than
    /// once, other than `--set`, the last counts. A size name may be one of
    /// `sizes`.
    func overrides(sizes: PaperSizes, arguments: [String]) throws(SettingsError) -> [Override] {
        var byOption: [(option: String, overrides: [Override])] = []
        func add(_ option: String, _ path: String, _ value: TOMLValue, _ name: String) {
            byOption.append((option, [Override(path: path, value: value, option: name)]))
        }
        if raw { byOption.append(("raw", Override.raw)) }
        if let sides { add("sides", "scan.sides", .string(sides == .duplex ? "duplex" : "front"), "--\(sides.rawValue)") }
        if let resolution { add("resolution", "scan.resolution", .integer(Int64(resolution)), "--resolution") }
        if let mode { add("mode", "image.mode", .string(mode.mode), mode == .autoColor ? "--auto-color" : "--\(mode.rawValue)") }
        if let paper { add("paper", "page.size", .string(paper), "--paper") }
        if let rotate { add("rotate", "page.rotate", Int64(rotate).map { .integer($0) } ?? .string(rotate), "--rotate") }
        if let blank { add("blank", "page.blank", .string(blank.value), "--\(blank.value)-blank") }
        if let ocr { add("ocr", "ocr.enabled", .bool(ocr), ocr ? "--ocr" : "--no-ocr") }
        if let lang {
            let value: TOMLValue = lang == "auto"
                ? .string("auto")
                : .array(lang.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) })
            add("lang", "ocr.languages", value, "--lang")
        }
        if let format {
            add("format", "output.format", .string(Settings.Format(fileExtension: format)?.rawValue ?? format), "--format")
        }
        if let directory { add("directory", "output.directory", .string(directory), "--directory") }
        if let nameTemplate { add("name", "name.template", .string(nameTemplate), "--name") }
        if open { add("open", "output.open", .bool(true), "--open") }
        var sets: [Override] = []
        for argument in set {
            sets.append(try Override.parseSet(argument, sizes: sizes))
        }

        var result: [Override] = []
        if let output, format == nil, let f = OutputName.format(of: output) {
            result.append(Override(path: "output.format", value: .string(f.rawValue), option: "OUTPUT"))
        }
        let typed = Self.settingOptions(in: arguments)
        for (index, option) in typed.enumerated() {
            if option == "set" {
                if !sets.isEmpty { result.append(sets.removeFirst()) }
            } else if !typed[(index + 1)...].contains(option), let i = byOption.firstIndex(where: { $0.option == option }) {
                result += byOption.remove(at: i).overrides
            }
        }
        // Not found in `arguments`: only for a command built without them.
        return result + sets + byOption.flatMap(\.overrides)
    }

    /// The options that set a setting, in the order they appear in
    /// `arguments`, each by the name of its group (`--keep-blank` is
    /// "blank", `-s` is "set"). It follows ArgumentParser's syntax as this
    /// command uses it: `--name value`, `--name=value`, grouped short flags
    /// (`-qv`), and `--` before positional arguments only.
    static func settingOptions(in arguments: [String]) -> [String] {
        let short: [Character: String] = ["p": "profile", "r": "resolution", "f": "format", "d": "directory", "n": "name",
                                          "s": "set", "q": "quiet", "v": "verbose", "h": "help"]
        let takesValue: Set = ["profile", "resolution", "paper", "rotate", "lang", "format", "directory", "name", "set", "reprocess"]
        let group = ["raw": "raw", "set": "set", "duplex": "sides", "simplex": "sides", "resolution": "resolution",
                     "color": "mode", "gray": "mode", "mono": "mode", "auto-color": "mode", "paper": "paper", "rotate": "rotate",
                     "auto-blank": "blank", "keep-blank": "blank", "drop-blank": "blank", "ocr": "ocr", "no-ocr": "ocr",
                     "lang": "lang", "format": "format", "directory": "directory", "name": "name", "open": "open"]
        var result: [String] = []
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            index += 1
            if argument == "--" { break }
            guard argument.hasPrefix("-"), argument.count > 1 else { continue }
            let body = argument.drop { $0 == "-" }.prefix { $0 != "=" }
            let names = argument.hasPrefix("--") ? [String(body)] : body.compactMap { short[$0] }
            result += names.compactMap { group[$0] }
            if let last = names.last, takesValue.contains(last), !argument.contains("=") { index += 1 }
        }
        return result
    }

    /// Built-in defaults, the profile, and the command line, resolved, with
    /// the size names of `store`.
    func resolveSettings(store: ProfileStore, arguments: [String]) throws(SettingsError) -> ResolvedSettings {
        let profile = try store.load(selector: profile.last)
        return try ResolvedSettings.resolve(profile: profile, overrides: overrides(sizes: store.sizes, arguments: arguments),
                                            sizes: store.sizes)
    }

    public mutating func run() async throws {
        try await run(configDirectory: ProfileStore.defaultConfigDirectory, arguments: Array(CommandLine.arguments.dropFirst()))
    }

    /// The run, with the configuration (profiles, names.toml, sizes.toml,
    /// calibration) from `configDirectory`; `arguments` are those the
    /// command was parsed from.
    mutating func run(configDirectory: URL, sessionRoot: URL = SessionFolder.defaultRoot,
                      messages: any TextSink = StandardError.shared, arguments: [String]) async throws {
        let store = ProfileStore(
            configDirectory: configDirectory,
            workingDirectory: URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        )
        guard let resolved = try execute(store: store, stdout: StandardOutput.shared, arguments: arguments) else { return }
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
                    finisher.mathRefinement = MathRefinement(
                        reader: BoundedMathReader(base: FoundationModelsMathReader(),
                                                  bound: ServiceBound("the system language model", seconds: ServiceBound.mathSeconds)),
                        isWord: { WordList.english.contains($0) })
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
            let templateGiven = resolved.isFromCommandLine("name.template")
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
            try await self.reprocess(reprocess, root: root, resolved: resolved, finisher: finisher, console: console)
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

    /// `--reprocess`: the pages of a session folder processed and saved
    /// again with the current settings.
    private func reprocess(_ argument: String, root: URL, resolved: ResolvedSettings, finisher: Finisher,
                           console: Console) async throws {
        var finisher = finisher
        let url: URL
        switch try Self.reprocessSource(argument, root: root, encoder: finisher.encoder) {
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
        Self.removeExpiredSessions(settings: resolved.settings, root: root, keeping: url, console: console)
        let record: SessionRecord
        do {
            record = try SessionRecord.read(url, skippingDamaged: skipDamaged)
        } catch where error.damagedPage {
            throw ExitError(.error, "\(error.message); nothing saved. To save the other pages: "
                + Self.reprocessCommand(url, "--skip-damaged"))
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
        if !nameKeys.contains(where: resolved.isFromCommandLine) {
            finisher.naming?.useRecorded(in: record.url)
        }
        let pages = try await Self.processedPages(record, queue: nil, finisher: finisher, console: console)
        // Ctrl+C cancels the save; SIGTERM and SIGHUP let it end.
        let cancel = SaveCancel(armed: true)
        let signals = SignalHandlers()
        signals.install { if $0 == SIGINT { cancel.interrupt() } }
        defer { signals.remove() }
        do {
            try await Self.save(pages, folder: record.url, typed: nil, scanDate: record.scanDate, finisher: finisher,
                                console: console, stdout: StandardOutput.shared, cancelled: cancel.check)
        } catch {
            throw Self.failure(error, folder: record.url)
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

    /// The command line that runs `--reprocess` on `url`, with `options`.
    static func reprocessCommand(_ url: URL, _ options: String = "") -> String {
        "scansnap --reprocess \(shellQuoted(url.path))" + (options.isEmpty ? "" : " " + options)
    }

    /// Where the raw pages of a session are, and how to save them.
    static func rawPagesHint(_ folder: URL, count: Int? = nil) -> String {
        "The \(count.map { "\($0) " } ?? "")raw pages are in \(folder.path); to save them: \(reprocessCommand(folder))"
    }

    /// The modes that need no scanner. Returns the settings when a session
    /// should run, nil when the command is done.
    func execute(store: ProfileStore, stdout: some TextSink, arguments: [String]) throws -> ResolvedSettings? {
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
        let resolved = try resolveSettings(store: store, arguments: arguments)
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
