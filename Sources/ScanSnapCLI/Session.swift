// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import IOKit
import ScanSnapCore
import ScanSnapImaging
import ScanSnapFirmware
import ScanSnapMac

/// A scanner that appeared on the bus, and how to open it.
struct ScannerConnection: Sendable {
    /// Opens the device. A device that went away throws
    /// `.transport(.disconnected)`.
    let open: @Sendable (_ trace: (@Sendable (String) -> Void)?) throws(DeviceError) -> any USBTransport
    /// Called once the connection is no longer needed, opened or not.
    let release: @Sendable () -> Void
}

/// Where scanners come from: the USB bus, or a simulation in tests.
struct DeviceEnvironment: Sendable {
    enum Notice: Sendable {
        case arrived(ScannerConnection)
        case removed
    }

    /// Whether a scanner is connected right now.
    let isPresent: @Sendable () -> Bool
    /// Arrivals and removals; a scanner already connected arrives at once.
    let watch: @Sendable () -> AsyncStream<Notice>
    let firmware: @Sendable () throws(DeviceError) -> Firmware

    /// The real scanner, through IOKit and IOUSBHost.
    static let usb = DeviceEnvironment(
        isPresent: {
            guard let service = DeviceWatcher.currentDevice() else { return false }
            IOObjectRelease(service)
            return true
        },
        watch: {
            AsyncStream { continuation in
                let watcher = DeviceWatcher()
                let task = Task {
                    for await event in watcher.events {
                        switch event {
                        case let .arrived(service): continuation.yield(.arrived(connection(service)))
                        case .removed: continuation.yield(.removed)
                        }
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        },
        firmware: { () throws(DeviceError) -> Firmware in try Firmware.load(embedded: EmbeddedFirmware.fileData) }
    )

    private static func connection(_ service: io_service_t) -> ScannerConnection {
        ScannerConnection(
            open: { (trace: (@Sendable (String) -> Void)?) throws(DeviceError) -> any USBTransport in
                do {
                    return try IOUSBHostTransport.open(service: service, retryFor: 5, trace: trace)
                } catch OpenError.gone {
                    throw .transport(.disconnected)
                } catch {
                    throw .transport(.failed(String(describing: error)))
                }
            },
            release: { IOObjectRelease(service) }
        )
    }
}

/// Everything the session reacts to, merged into one stream.
enum SessionInput: Sendable {
    case device(DeviceEnvironment.Notice)
    case event(SessionMachine.Input)
    /// The proposed name may have changed.
    case proposal
}

/// One run of `scansnap`: wait for the scanner, connect, and react to the
/// button, the keyboard, signals, and the chute, as `SessionMachine`
/// decides. Scans go to the session folder; `ScanSnapCommand.conclude` saves.
final class Session: @unchecked Sendable {
    struct Options {
        var noWait = false
        var once = false
        /// Read lines from stdin and handle SIGINT, SIGTERM, SIGHUP. Off in
        /// tests, which send the inputs themselves.
        var attachTerminal = true
        var interactive = isatty(0) != 0
        var folderRoot = SessionFolder.defaultRoot
        var environment = ProcessInfo.processInfo.environment
        /// The proposed name for a page count and scan date, shown above the
        /// save prompt whenever it changes.
        var proposal: (@Sendable (_ pages: Int, _ scanDate: Date) -> String?)?
        /// The proposed name as a name to type, which fills the line after
        /// the prompt.
        var editableProposal: (@Sendable (_ pages: Int, _ scanDate: Date) -> String?)?
        /// Works out the proposal from the pages' text as it arrives.
        var naming: Naming?
        /// Processes pages in the background as they arrive.
        var processor: PageProcessor?
        /// Text recognition, alongside the processing.
        var recognition: ProcessingQueue.Recognition?
    }

    let settings: Settings
    let console: Console
    let options: Options
    let settingsTOML: String
    let devices: DeviceEnvironment
    private let state = ScanState()
    private(set) var folder: SessionFolder?
    /// The background processing, when `options.processor` is set.
    private(set) var processing: ProcessingQueue?
    private var machine: SessionMachine

    private let inputs: AsyncStream<SessionInput>
    private let feed: AsyncStream<SessionInput>.Continuation
    /// What was typed or signaled and not yet taken, and whether stdin
    /// has ended.
    private let typed = TypedInput()
    /// Armed while the session's pages are saved: Ctrl+C then cancels the
    /// save.
    let saveCancel = SaveCancel()
    /// A scanner that arrived while the device thread of the one before was
    /// still ending, started once that one is released.
    private var waitingConnection: ScannerConnection?
    private var signalSources: [any DispatchSourceSignal] = []
    private var monitor: ScannerMonitor?
    private var shownProposal: String?

    init(settings: Settings, console: Console, options: Options, settingsTOML: String,
         devices: DeviceEnvironment = .usb) {
        self.settings = settings
        self.console = console
        self.options = options
        self.settingsTOML = settingsTOML
        self.devices = devices
        machine = SessionMachine(once: options.once, finishOnClose: settings.scan.finishOnClose,
                                 interactive: options.interactive)
        (inputs, feed) = AsyncStream.makeStream(of: SessionInput.self, bufferingPolicy: .unbounded)
    }

    /// Feeds an input to the session, as stdin and the signal handlers do.
    /// Safe from any thread.
    func send(_ input: SessionMachine.Input) {
        if input == .interrupt { saveCancel.interrupt() }
        typed.received(input)
        feed.yield(.event(input))
    }

    /// The raw page files written so far.
    var pageFiles: [URL] { state.files }

    /// When the first sheet went in.
    var scanDate: Date? { state.scanDate }

    /// Waits for the page writes, and removes the folder if no page was
    /// scanned. Returns write errors. The folder stays held until
    /// `releaseFolder`, so that no other run's cleanup removes it while its
    /// pages are processed and saved, or while a failed save asks again.
    func closeFolder() -> [String] {
        guard let folder else { return [] }
        let errors = folder.waitUntilWritten()
        if state.files.isEmpty {
            console.detachLog()
            folder.unlock()
            try? FileManager.default.removeItem(at: folder.url)
            self.folder = nil
        }
        return errors
    }

    /// Lets later runs clean the folder up when it expires.
    func releaseFolder() {
        folder?.unlock()
    }

    func run() async throws -> SessionMachine.Outcome {
        if !devices.isPresent() {
            if options.noWait {
                throw ExitError(.noScanner, "no scanner connected (open the chute to power it on)")
            }
            console.status("waiting for the scanner (open the chute to power it on)")
        }
        do {
            folder = try SessionFolder.create(root: options.folderRoot, settingsTOML: settingsTOML)
            if let folder {
                folder.describe(["scansnap": .string(ScanSnapCommand.fullVersion)])
                console.attachLog(folder.url.appending(path: SessionLog.fileName),
                                  header: "session by scansnap \(ScanSnapCommand.fullVersion): \(ScanSnapCommand.commandLine)")
            }
            if let processor = options.processor, let folder {
                let queue = ProcessingQueue(processor: processor, folder: folder.url, console: console,
                                            recognition: options.recognition, waitForFiles: { _ = folder.waitUntilWritten() })
                processing = queue
                if let naming = options.naming {
                    let order = settings.scan.duplexOrder
                    queue.observe { [weak queue] in
                        guard let queue else { return }
                        naming.consider(queue.snapshot(order: order), final: false)
                    }
                    let feed = self.feed
                    naming.observe { feed.yield(.proposal) }
                }
            }
        } catch {
            throw ExitError(.error, "cannot create the session folder: \(error.localizedDescription)")
        }
        if options.attachTerminal {
            installSignalHandlers()
            // --once scans what is in the chute and ends by itself; stdin is
            // not part of it, so a script's closed stdin does not end it early.
            if !options.once { startReadingStandardInput() }
        }
        let feed = self.feed
        let notices = devices.watch()
        let watching = Task.detached {
            for await notice in notices { feed.yield(.device(notice)) }
        }
        defer { watching.cancel() }

        for await input in inputs {
            let effects: [SessionMachine.Effect]
            switch input {
            case let .device(.arrived(connection)):
                effects = machine.handle(.scannerArrived)
                if effects.contains(.startDevice) {
                    startDeviceThread(connection)
                } else {
                    // The device thread of the scanner before may still be
                    // ending (the chute was cycled): this one starts once
                    // that thread is released.
                    waitingConnection?.release()
                    waitingConnection = connection
                }
            case .device(.removed):
                console.detail("scanner removed from the bus")
                // A scanner kept for later may be the one that left.
                waitingConnection?.release()
                waitingConnection = nil
                continue
            case .proposal:
                showProposal()
                continue
            case let .event(event):
                typed.taken(event)
                switch event {
                case .line: console.promptAnswered()
                case .endOfInput: console.promptAnswered(endOfInput: true)
                default: break
                }
                effects = machine.handle(event)
                if event == .released, let connection = waitingConnection {
                    waitingConnection = nil
                    let next = machine.handle(.scannerArrived)
                    if next.contains(.startDevice) {
                        startDeviceThread(connection)
                    } else {
                        connection.release()
                    }
                }
            }
            for effect in effects {
                switch effect {
                case let .status(message): console.status(message)
                case let .detail(message): console.detail(message)
                case let .warning(message): console.warning(message)
                case let .prompt(text):
                    showProposal()
                    console.showPrompt(promptText(text))
                case .startDevice: break
                case .requestScan: monitor?.requestScan()
                case .stopFeed: monitor?.stopFeed()
                case .stopDevice: monitor?.stop()
                case let .end(outcome):
                    console.dismissPrompt()
                    waitingConnection?.release()
                    waitingConnection = nil
                    return outcome
                }
            }
        }
        return .finished(name: nil)
    }

    /// Prints the proposed name when it is known and differs from the one
    /// shown last.
    private func showProposal() {
        guard state.pageCount > 0 else { return }
        let date = state.scanDate ?? Date()
        if let editable = options.editableProposal { console.propose(editable(state.pageCount, date)) }
        guard let proposal = options.proposal?(state.pageCount, date), proposal != shownProposal else { return }
        shownProposal = proposal
        console.status("proposed name: \(proposal)")
    }

    private func startDeviceThread(_ connection: ScannerConnection) {
        let firmware = devices.firmware
        let monitor = ScannerMonitor { () throws(DeviceError) -> Firmware in try firmware() }
        self.monitor = monitor
        let scan = scanAction(monitor: monitor)
        let feed = self.feed
        let console = self.console
        let verbose = console.level == .verbose
        let start = Date()
        let stamp: @Sendable (String) -> Void = {
            console.detail(String(format: "usb %7.3f s: ", Date().timeIntervalSince(start)) + $0)
        }
        Task.detached { () async -> Void in
            await DeviceThread.run(name: "scansnap.usb") { () -> Void in
                defer { connection.release() }
                let transport: any USBTransport
                do throws(DeviceError) {
                    transport = try connection.open(verbose ? stamp : nil)
                } catch {
                    feed.yield(.event(.scanner(error.isDisconnect ? .disconnected : .failed(error))))
                    return
                }
                defer { transport.close() }
                let scanner = Scanner(transport: transport)
                if verbose { scanner.trace = stamp }
                monitor.run(scanner, report: { feed.yield(.event(.scanner($0))) }, scan: scan)
            }
            feed.yield(.event(.released))
        }
    }

    /// What the device thread does when a scan is asked for: scan the stack
    /// into the session folder, then report how many sheets it read. A feed
    /// error that leaves the scanner on the bus is reported and the session
    /// goes on; a disconnect ends the monitor.
    private func scanAction(monitor: ScannerMonitor) -> @Sendable (ScanSnapCore.Scanner, Bool) throws(DeviceError) -> Void {
        let state = self.state
        let feed = self.feed
        let folder = self.folder!
        let processing = self.processing
        let resolution = settings.scan.resolution
        let sides: [Side] = switch settings.scan.sides {
        case .duplex: [.front, .back]
        case .front: [.front]
        case .back: [.back]
        }
        var targets = CalibrationTargets()
        // For measuring on hardware; not a setting. "FRONT,BACK", or one
        // value for both heads.
        if let text = options.environment["SCANSNAP_WHITE_TARGET"] {
            let values = text.split(separator: ",").compactMap { Double($0) }
            if values.count == 1 { targets.white = [values[0], values[0]] }
            if values.count == 2 { targets.white = values }
        }
        let traceCommands = options.environment["SCANSNAP_USB_TRACE"] == "1"
        return { [targets] (scanner: ScanSnapCore.Scanner, usbPower: Bool) throws(DeviceError) -> Void in
            let batch = state.nextBatch()
            let acquisition = try Acquisition(scanner: scanner, usbPower: usbPower, resolution: resolution,
                                              sides: sides, targets: targets)
            acquisition.traceCommands = traceCommands
            folder.describe([
                "resolution": .integer(Int64(resolution)),
                "native_resolution": .array([.integer(Int64(acquisition.mode.xResolution)),
                                             .integer(Int64(acquisition.mode.yResolution))]),
                "front_lead_in_lines": .integer(Int64(resolution / 2)),
            ])
            let sheetsBefore = state.sheetCount
            feed.yield(.event(.batchStarted))
            var recorded = false
            do throws(DeviceError) {
                _ = try acquisition.scanStack(
                    firstSheet: sheetsBefore + 1,
                    // A raw page that could not be written stops the stack
                    // at the next sheet.
                    shouldStop: { monitor.shouldEndFeed || folder.firstError != nil },
                    sheetStarted: { number in
                        state.markScanned()
                        if !recorded {
                            recorded = true
                            folder.recordBatch(batch, calibration: acquisition.calibration, targets: acquisition.targets,
                                               resolution: resolution, usbPower: usbPower)
                        }
                        feed.yield(.event(.sheetStarted(number: number, pages: state.pageCount)))
                    },
                    sheetDone: { sheet in
                        let files = folder.add(sheet, batch: batch, resolution: resolution)
                        state.add(files)
                        processing?.submit(sheet: sheet.number, pages: zip(sheet.pages, files).map {
                            (side: $0.0.side, file: $0.1, resolution: resolution)
                        })
                    })
            } catch {
                // The acquisition has read what the failed exchange left
                // and asked for the status: a scanner that did not answer
                // ends the session, one that did is asked for the sheet
                // again.
                if error.isDisconnect || error.isUnresponsive { throw error }
                feed.yield(.event(.feedError(sheet: state.sheetCount + 1, message: error.description)))
            }
            if let failure = folder.firstError {
                feed.yield(.event(.rawPageNotWritten(failure)))
            }
            feed.yield(.event(.batchFinished(sheets: state.sheetCount - sheetsBefore, pages: state.pageCount)))
        }
    }

    // MARK: Inputs

    /// Whether a save that failed can ask for another name: a person at a
    /// terminal, outside `--once`.
    var canAsk: Bool { options.interactive && !options.once }

    enum Answer: Equatable { case line(String), endOfInput, interrupt }

    /// After `run`: shows `prompt` and waits for the next line typed, or
    /// for Ctrl+D or a signal. Whatever was typed or signaled before the
    /// prompt appeared is discarded, and once stdin has ended nothing is
    /// asked: the answer is `.endOfInput` at once.
    func ask(_ prompt: String, fill: String? = nil) async -> Answer {
        if typed.hasEnded { return .endOfInput }
        var stale = typed.pending
        console.showPrompt(promptText(prompt), fill: fill)
        for await input in inputs {
            guard case let .event(event) = input else { continue }
            typed.taken(event)
            if TypedInput.isPress(event) && stale > 0 {
                stale -= 1
                continue
            }
            switch event {
            case let .line(text):
                console.promptAnswered()
                return .line(text)
            case .endOfInput, .terminate:
                console.promptAnswered(endOfInput: true)
                return .endOfInput
            case .interrupt:
                console.promptAnswered(endOfInput: true)
                return .interrupt
            default:
                continue
            }
        }
        return .endOfInput
    }

    /// The save prompt: short while the line is edited, since the proposed
    /// name is on the line.
    private func promptText(_ text: String) -> String {
        console.isEditing ? Console.editingPrompt : text
    }

    /// Restores the default signal handling and the terminal's mode, once
    /// nothing more will be asked.
    func detachTerminal() {
        removeSignalHandlers()
        console.stopEditing()
        RawTerminal.restore()
    }

    private func installSignalHandlers() {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            let feed = self.feed
            let typed = self.typed
            let saveCancel = self.saveCancel
            source.setEventHandler {
                let input: SessionMachine.Input = number == SIGINT ? .interrupt : .terminate
                if number == SIGINT { saveCancel.interrupt() }
                typed.received(input)
                feed.yield(.event(input))
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func removeSignalHandlers() {
        guard !signalSources.isEmpty else { return }
        for source in signalSources { source.cancel() }
        signalSources = []
        for number in [SIGINT, SIGTERM, SIGHUP] { signal(number, SIG_DFL) }
    }

    private func startReadingStandardInput() {
        if console.drawsOnTerminal && isatty(STDIN_FILENO) != 0 && RawTerminal.enter() {
            startReadingKeys()
            return
        }
        let feed = self.feed
        let typed = self.typed
        let thread = Thread {
            while let line = readLine(strippingNewline: true) {
                typed.received(.line(line))
                feed.yield(.event(.line(line)))
            }
            typed.received(.endOfInput)
            feed.yield(.event(.endOfInput))
        }
        thread.name = "scansnap.stdin"
        thread.start()
    }

    /// Reads the keys from a terminal in raw mode, for the line editor that
    /// the console draws: Enter gives the line typed, and Ctrl+D on an
    /// empty line ends the input.
    private func startReadingKeys() {
        let feed = self.feed
        let typed = self.typed
        let console = self.console
        console.startEditing()
        let thread = Thread {
            var decoder = KeyDecoder()
            var bytes = [UInt8](repeating: 0, count: 1024)
            reading: while true {
                var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                // A lone ESC is a key of its own when nothing follows soon.
                let ready = poll(&descriptor, 1, decoder.isWaiting ? 50 : -1)
                let keys: [TerminalKey]
                if ready == 0 {
                    keys = decoder.flush()
                } else if ready < 0 {
                    if errno == EINTR { continue }
                    break
                } else {
                    let count = read(STDIN_FILENO, &bytes, bytes.count)
                    if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                    if count <= 0 { break }
                    keys = decoder.decode(Array(bytes[..<count]))
                }
                for key in keys {
                    switch console.type(key) {
                    case let .submit(line):
                        typed.received(.line(line))
                        feed.yield(.event(.line(line)))
                    case .endOfInput:
                        break reading
                    case .changed, .unchanged:
                        break
                    }
                }
            }
            console.stopEditing()
            RawTerminal.restore()
            typed.received(.endOfInput)
            feed.yield(.event(.endOfInput))
        }
        thread.name = "scansnap.keys"
        thread.start()
    }
}

/// The inputs from a person (lines, Ctrl+C, SIGTERM, SIGHUP) sent and not
/// yet taken, so that a prompt can pass by those that came before it, and
/// whether stdin has ended.
final class TypedInput: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting = 0
    private var ended = false

    static func isPress(_ input: SessionMachine.Input) -> Bool {
        switch input {
        case .line, .interrupt, .terminate: true
        default: false
        }
    }

    func received(_ input: SessionMachine.Input) {
        lock.withLock {
            if Self.isPress(input) { waiting += 1 }
            if input == .endOfInput { ended = true }
        }
    }

    func taken(_ input: SessionMachine.Input) {
        guard Self.isPress(input) else { return }
        lock.withLock { waiting = max(0, waiting - 1) }
    }

    var pending: Int { lock.withLock { waiting } }
    var hasEnded: Bool { lock.withLock { ended } }
}

/// Counters shared between the session and the device thread.
final class ScanState: @unchecked Sendable {
    private let lock = NSLock()
    private var batches = 0
    private var sheets = 0
    private var pages: [URL] = []
    private var firstSheet: Date?

    func nextBatch() -> Int { lock.withLock { batches += 1; return batches } }
    var sheetCount: Int { lock.withLock { sheets } }
    var pageCount: Int { lock.withLock { pages.count } }
    var files: [URL] { lock.withLock { pages } }
    var scanDate: Date? { lock.withLock { firstSheet } }

    func markScanned() { lock.withLock { if firstSheet == nil { firstSheet = Date() } } }

    func add(_ files: [URL]) {
        lock.withLock {
            sheets += 1
            pages += files
        }
    }
}
