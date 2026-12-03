// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization

/// What the scanner reports while a session waits for the button.
public enum ScannerEvent: Equatable, Sendable {
    case connected(model: String, firmwareUploaded: Bool, usbPower: Bool)
    case buttonPressed(paperInHopper: Bool)
    case paperLoaded
    case paperRemoved
    case coverOpened
    case coverClosed
    case asleep
    case awake
    /// The device left the bus (the chute closed).
    case disconnected
    case failed(DeviceError)
    /// The monitor stopped because it was asked to.
    case stopped
}

/// Runs on the thread that owns the device: the attach sequence (drain,
/// `1b 03`, firmware, `1b 13`), then polls `1b 33` and reports changes until
/// asked to stop or the device goes away. Every exchange completes before
/// the stop flag is checked, so no command is abandoned between write and read.
public final class ScannerMonitor: Sendable {
    private let firmware: @Sendable () throws(DeviceError) -> Firmware
    private let stopRequested = Atomic<Bool>(false)
    private let scanRequested = Atomic<Bool>(false)
    private let feedStopRequested = Atomic<Bool>(false)
    public let pollInterval: TimeInterval
    /// Whether a button press with paper in the chute starts a scan.
    public let scanOnButton: Bool

    public init(pollInterval: TimeInterval = 0.1, scanOnButton: Bool = true,
                firmware: @escaping @Sendable () throws(DeviceError) -> Firmware) {
        self.pollInterval = pollInterval
        self.scanOnButton = scanOnButton
        self.firmware = firmware
    }

    /// Asks for a scan at the next poll, as if the button had been pressed.
    /// Safe from any thread.
    public func requestScan() {
        scanRequested.store(true, ordering: .sequentiallyConsistent)
    }

    /// Asks the loop to stop after the current exchange. Safe from any thread.
    public func stop() {
        stopRequested.store(true, ordering: .sequentiallyConsistent)
    }

    public var isStopRequested: Bool { stopRequested.load(ordering: .sequentiallyConsistent) }

    /// Asks a running scan to pull in no further sheet. The sheet being read
    /// is finished, and the monitor goes on polling. Safe from any thread.
    public func stopFeed() {
        feedStopRequested.store(true, ordering: .sequentiallyConsistent)
    }

    /// Whether the scan should end after the current sheet: the feed or the
    /// whole monitor was asked to stop.
    public var shouldEndFeed: Bool {
        isStopRequested || feedStopRequested.load(ordering: .sequentiallyConsistent)
    }

    /// The attach sequence. Returns the `.connected` event.
    public func attach(_ scanner: Scanner) throws(DeviceError) -> ScannerEvent {
        scanner.drainStaleInput()
        let status = try scanner.status()
        var uploaded = false
        if !status.firmwareLoaded {
            let fw = try firmware()
            try scanner.uploadFirmware(fw)
            uploaded = true
        }
        let (_, model) = try scanner.identity()
        return .connected(model: model, firmwareUploaded: uploaded, usbPower: try scanner.status().usbPower)
    }

    /// The differences between two sensor readings, as events.
    public static func changes(from old: HardwareStatus?, to new: HardwareStatus) -> [ScannerEvent] {
        var events: [ScannerEvent] = []
        if new.coverOpen != (old?.coverOpen ?? false) { events.append(new.coverOpen ? .coverOpened : .coverClosed) }
        if let old {
            if new.paperInHopper != old.paperInHopper { events.append(new.paperInHopper ? .paperLoaded : .paperRemoved) }
            if new.asleep != old.asleep { events.append(new.asleep ? .asleep : .awake) }
        } else if new.paperInHopper {
            events.append(.paperLoaded)
        }
        if new.buttonPressed && !(old?.buttonPressed ?? false) {
            events.append(.buttonPressed(paperInHopper: new.paperInHopper))
        }
        return events
    }

    /// Attaches and polls until stopped. Every event goes to `report`; the
    /// last one is `.stopped`, `.disconnected`, or `.failed`. A scan, when
    /// the button or `requestScan` asks for one, runs through `scan` on this
    /// thread, with the power source the attach found.
    public func run(_ scanner: Scanner, report: (ScannerEvent) -> Void,
                    scan: ((Scanner, _ usbPower: Bool) throws(DeviceError) -> Void)? = nil) {
        do {
            let connected = try attach(scanner)
            report(connected)
            guard case let .connected(_, _, usbPower) = connected else { return }
            var last: HardwareStatus?
            while !isStopRequested {
                if let now = try scanner.hardwareStatus() {
                    let pressed = now.buttonPressed && !(last?.buttonPressed ?? false)
                    for event in Self.changes(from: last, to: now) { report(event) }
                    if now != last { scanner.trace?("1b 33: \(hex(now.bytes))  \(now.summary)") }
                    last = now
                    let requested = scanRequested.exchange(false, ordering: .sequentiallyConsistent)
                    if let scan, !isStopRequested, requested || (scanOnButton && pressed && now.paperInHopper) {
                        feedStopRequested.store(false, ordering: .sequentiallyConsistent)
                        try scan(scanner, usbPower)
                        // Read the sensors afresh, so the next poll reports
                        // what the scan left (an empty chute, usually).
                        last = nil
                        continue
                    }
                }
                sleep(pollInterval)
            }
            report(.stopped)
        } catch {
            report(error.isDisconnect ? .disconnected : .failed(error))
        }
    }

    /// Sleeps in short steps so that a stop request is seen quickly.
    private func sleep(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while !isStopRequested, Date() < end {
            Thread.sleep(forTimeInterval: min(0.02, end.timeIntervalSinceNow))
        }
    }
}

/// Runs a closure on its own thread, as the driver rules require for the
/// transfer loop, and lets async code wait for it.
public enum DeviceThread {
    public static func run<T: Sendable>(name: String, _ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                continuation.resume(returning: body())
            }
            thread.name = name
            thread.qualityOfService = .userInteractive
            thread.stackSize = 4 << 20
            thread.start()
        }
    }
}
