// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import IOKit
import ScanSnapCore
import ScanSnapMac

/// Everything the session reacts to, merged into one stream.
enum SessionInput: Sendable {
    case device(DeviceWatcher.Event)
    case scanner(ScannerEvent)
    /// The device thread ended and released the device.
    case released
    /// A scan of the chute ended; `sheets` is 0 when it was empty.
    case batchFinished(sheets: Int)
    case line(String)
    case endOfInput
    case signal(Int32)
}

/// One run of `scansnap`: wait for the scanner, connect, and react to the
/// button, the keyboard, signals, and the chute. Scans go to the session
/// folder; saving a document arrives in M4.
final class Session {
    let settings: Settings
    let console: Console
    let noWait: Bool
    let once: Bool
    let settingsTOML: String
    private let state = ScanState()
    private(set) var folder: SessionFolder?

    private let inputs: AsyncStream<SessionInput>
    private let feed: AsyncStream<SessionInput>.Continuation
    private var signalSources: [any DispatchSourceSignal] = []
    private var watcher: DeviceWatcher?
    private var monitor: ScannerMonitor?
    private var connected = false

    init(settings: Settings, console: Console, noWait: Bool, once: Bool, settingsTOML: String) {
        self.settings = settings
        self.console = console
        self.noWait = noWait
        self.once = once
        self.settingsTOML = settingsTOML
        (inputs, feed) = AsyncStream.makeStream(of: SessionInput.self, bufferingPolicy: .unbounded)
    }

    enum Outcome {
        case finished
        case cancelled
        case failed(String)
    }

    /// The raw page files written so far.
    var pageFiles: [URL] { state.files }

    /// Waits for the page writes, and removes the folder if no page was
    /// scanned. Returns write errors.
    func closeFolder() -> [String] {
        guard let folder else { return [] }
        let errors = folder.waitUntilWritten()
        if state.files.isEmpty {
            try? FileManager.default.removeItem(at: folder.url)
            self.folder = nil
        }
        return errors
    }

    func run() async throws -> Outcome {
        if let present = DeviceWatcher.currentDevice() {
            IOObjectRelease(present)
        } else if noWait {
            throw ExitError(.noScanner, "no scanner connected (open the chute to power it on)")
        } else {
            console.status("waiting for the scanner (open the chute to power it on)")
        }
        do {
            folder = try SessionFolder.create(settingsTOML: settingsTOML)
        } catch {
            throw ExitError(.error, "cannot create the session folder: \(error.localizedDescription)")
        }
        installSignalHandlers()
        // --once scans what is in the chute and ends by itself; stdin is not
        // part of it, so a script's closed stdin does not end it early.
        if !once { startReadingStandardInput() }
        let watcher = DeviceWatcher()
        self.watcher = watcher
        let feed = self.feed
        Task.detached {
            for await event in watcher.events { feed.yield(.device(event)) }
        }

        var finishing: Outcome?
        var deviceThreadRunning = false
        defer { removeSignalHandlers() }

        for await input in inputs {
            switch input {
            case let .device(.arrived(service)):
                guard !deviceThreadRunning, finishing == nil else {
                    IOObjectRelease(service)
                    continue
                }
                deviceThreadRunning = true
                startDeviceThread(service: service)

            case .device(.removed):
                console.detail("scanner removed from the bus")

            case let .scanner(event):
                if let outcome = handle(event) { finishing = finishing ?? outcome }

            case let .batchFinished(sheets):
                if once {
                    if finishing == nil { finishing = .finished }
                    _ = stopDevice(running: deviceThreadRunning)
                } else if sheets == 0 {
                    console.status("the chute is empty. Load paper and press Scan.")
                } else {
                    console.status("chute empty, \(state.pageCount) pages so far. Load more and press Scan, or save.")
                }

            case .released:
                deviceThreadRunning = false
                monitor = nil
                connected = false
                if let finishing { return finishing }

            case .line, .endOfInput:
                if finishing == nil { finishing = .finished }
                if !stopDevice(running: deviceThreadRunning) { return finishing! }

            case let .signal(number):
                let outcome: Outcome = number == SIGINT ? .cancelled : .finished
                if finishing == nil { finishing = outcome }
                if !stopDevice(running: deviceThreadRunning) { return finishing! }
            }
        }
        return finishing ?? .finished
    }

    /// Asks the device thread to stop. Returns false if none is running.
    private func stopDevice(running: Bool) -> Bool {
        guard running else { return false }
        monitor?.stop()
        return true
    }

    /// Reports a scanner event; returns an outcome when it ends the session.
    private func handle(_ event: ScannerEvent) -> Outcome? {
        switch event {
        case let .connected(model, uploaded, usbPower):
            connected = true
            let name = model.isEmpty ? "ScanSnap S1300" : model
            folder?.describe(["model": .string(name), "power": .string(usbPower ? "usb" : "ac")])
            console.status("\(name) connected, firmware loaded")
            console.detail(uploaded ? "firmware uploaded" : "firmware was already loaded")
            console.detail(usbPower ? "power: USB bus" : "power: AC adapter")
            if once {
                console.status("scanning the chute")
            } else {
                console.status("ready. Load paper and press Scan. Enter saves, Ctrl+C cancels.")
            }
        case let .buttonPressed(paper):
            if !paper {
                console.status("Scan pressed, but the chute is empty. Load paper and press Scan.")
            }
        case .paperLoaded: console.status("paper in the chute")
        case .paperRemoved: console.status("chute empty")
        case .coverOpened: console.status("the cover is open; close it to continue")
        case .coverClosed: console.status("cover closed")
        case .asleep: console.detail("scanner asleep (it wakes on the next command)")
        case .awake: console.detail("scanner awake")
        case .disconnected:
            if connected {
                console.status("chute closed")
            } else {
                console.status("the scanner disconnected while connecting")
            }
            if settings.scan.finishOnClose { return .finished }
            console.status("waiting for the scanner (open the chute to continue)")
        case let .failed(error):
            return .failed(error.description)
        case .stopped:
            break
        }
        return nil
    }

    private func startDeviceThread(service: io_service_t) {
        let monitor = ScannerMonitor { () throws(DeviceError) -> Firmware in
            try Firmware(contentsOf: Firmware.defaultURL)
        }
        self.monitor = monitor
        if once { monitor.requestScan() }
        let scan = scanAction(monitor: monitor)
        let feed = self.feed
        let console = self.console
        let verbose = console.level == .verbose
        let start = Date()
        let stamp: @Sendable (String) -> Void = { console.detail(String(format: "usb %7.3f s: ", Date().timeIntervalSince(start)) + $0) }
        Task.detached { () async -> Void in
            await DeviceThread.run(name: "scansnap.usb") { () -> Void in
                defer { IOObjectRelease(service) }
                let transport: IOUSBHostTransport
                do {
                    transport = try IOUSBHostTransport.open(service: service, retryFor: 5, trace: verbose ? { stamp($0) } : nil)
                } catch OpenError.gone {
                    feed.yield(.scanner(.disconnected))
                    return
                } catch {
                    feed.yield(.scanner(.failed(.transport(.failed(String(describing: error))))))
                    return
                }
                defer { transport.close() }
                let scanner = Scanner(transport: transport)
                if verbose { scanner.trace = { stamp($0) } }
                monitor.run(scanner, report: { feed.yield(.scanner($0)) }, scan: scan)
            }
            feed.yield(.released)
        }
    }

    /// What the device thread does when a scan is asked for: scan the stack
    /// into the session folder, then report how many sheets it read.
    private func scanAction(monitor: ScannerMonitor) -> @Sendable (ScanSnapCore.Scanner, Bool) throws(DeviceError) -> Void {
        let state = self.state
        let feed = self.feed
        let console = self.console
        let folder = self.folder!
        let resolution = settings.scan.resolution
        let sides: [Side] = switch settings.scan.sides {
        case .duplex: [.front, .back]
        case .front: [.front]
        case .back: [.back]
        }
        return { (scanner: ScanSnapCore.Scanner, usbPower: Bool) throws(DeviceError) -> Void in
            let batch = state.nextBatch()
            var targets = CalibrationTargets()
            // For measuring on hardware; not a setting.
            // "FRONT,BACK" or one value for both.
            if let text = ProcessInfo.processInfo.environment["SCANSNAP_WHITE_TARGET"] {
                let values = text.split(separator: ",").compactMap { Double($0) }
                if values.count == 1 { targets.white = [values[0], values[0]] }
                if values.count == 2 { targets.white = values }
            }
            let acquisition = try Acquisition(scanner: scanner, usbPower: usbPower, resolution: resolution,
                                              sides: sides, targets: targets)
            acquisition.traceCommands = ProcessInfo.processInfo.environment["SCANSNAP_USB_TRACE"] == "1"
            folder.describe([
                "resolution": .integer(Int64(resolution)),
                "native_resolution": .array([.integer(Int64(acquisition.mode.xResolution)),
                                             .integer(Int64(acquisition.mode.yResolution))]),
                "front_lead_in_lines": .integer(Int64(resolution / 2)),
            ])
            var calibrated = false
            let sheets = try acquisition.scanStack(
                firstSheet: state.sheetCount + 1,
                shouldStop: { monitor.isStopRequested },
                sheetStarted: { number in
                    if !calibrated {
                        calibrated = true
                        folder.recordBatch(batch, calibration: acquisition.calibration, targets: acquisition.targets)
                    }
                    console.status("scanning, sheet \(number) (\(state.pageCount) pages)")
                },
                sheetDone: { sheet in
                    state.add(folder.add(sheet, batch: batch, resolution: resolution))
                })
            feed.yield(.batchFinished(sheets: sheets))
        }
    }

    // MARK: Inputs

    private func installSignalHandlers() {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            let feed = self.feed
            source.setEventHandler { feed.yield(.signal(number)) }
            source.resume()
            signalSources.append(source)
        }
    }

    private func removeSignalHandlers() {
        for source in signalSources { source.cancel() }
        signalSources = []
        for number in [SIGINT, SIGTERM, SIGHUP] { signal(number, SIG_DFL) }
    }

    private func startReadingStandardInput() {
        let feed = self.feed
        let thread = Thread {
            while let line = readLine(strippingNewline: true) {
                feed.yield(.line(line))
            }
            feed.yield(.endOfInput)
        }
        thread.name = "scansnap.stdin"
        thread.start()
    }
}

/// Counters shared between the session and the device thread.
final class ScanState: @unchecked Sendable {
    private let lock = NSLock()
    private var batches = 0
    private var sheets = 0
    private var pages: [URL] = []

    func nextBatch() -> Int { lock.withLock { batches += 1; return batches } }
    var sheetCount: Int { lock.withLock { sheets } }
    var pageCount: Int { lock.withLock { pages.count } }
    var files: [URL] { lock.withLock { pages } }

    func add(_ files: [URL]) {
        lock.withLock {
            sheets += 1
            pages += files
        }
    }
}
