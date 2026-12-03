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
    case line(String)
    case endOfInput
    case signal(Int32)
}

/// One run of `scansnap`: wait for the scanner, connect, and react to the
/// button, the keyboard, signals, and the chute. Scanning
/// itself arrives in M2; this is the M1 part.
final class Session {
    let settings: Settings
    let console: Console
    let noWait: Bool

    private let inputs: AsyncStream<SessionInput>
    private let feed: AsyncStream<SessionInput>.Continuation
    private var signalSources: [any DispatchSourceSignal] = []
    private var watcher: DeviceWatcher?
    private var monitor: ScannerMonitor?
    private var connected = false

    init(settings: Settings, console: Console, noWait: Bool) {
        self.settings = settings
        self.console = console
        self.noWait = noWait
        (inputs, feed) = AsyncStream.makeStream(of: SessionInput.self, bufferingPolicy: .unbounded)
    }

    enum Outcome {
        case finished
        case cancelled
        case failed(String)
    }

    func run() async throws -> Outcome {
        if let present = DeviceWatcher.currentDevice() {
            IOObjectRelease(present)
        } else if noWait {
            throw ExitError(.noScanner, "no scanner connected (open the chute to power it on)")
        } else {
            console.status("waiting for the scanner (open the chute to power it on)")
        }
        installSignalHandlers()
        startReadingStandardInput()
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
            console.status("\(model.isEmpty ? "ScanSnap S1300" : model) connected, firmware loaded")
            console.detail(uploaded ? "firmware uploaded" : "firmware was already loaded")
            console.detail(usbPower ? "power: USB bus" : "power: AC adapter")
            console.status("ready. Load paper and press Scan. Enter saves, Ctrl+C cancels.")
        case let .buttonPressed(paper):
            if paper {
                console.status("Scan pressed (scanning arrives in milestone M2)")
            } else {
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
                monitor.run(scanner) { feed.yield(.scanner($0)) }
            }
            feed.yield(.released)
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
