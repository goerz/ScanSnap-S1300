// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The decisions of one session, apart from its inputs and outputs: what
/// the keys, the signals, the button, and the chute do while waiting and
/// while paper is feeding, and when the session ends. It takes inputs and
/// returns effects for the caller to carry out, so every transition can be
/// tested without a scanner or a terminal.
public struct SessionMachine: Sendable {
    public enum Input: Equatable, Sendable {
        /// The scanner appeared on the bus.
        case scannerArrived
        /// Something the device thread reported.
        case scanner(ScannerEvent)
        /// A scan of the chute began.
        case batchStarted
        /// Sheet `number` is in and being read; `pages` were read before it.
        case sheetStarted(number: Int, pages: Int)
        /// The feed failed while reading `sheet`, which is discarded. The
        /// scanner still answers, so the session goes on.
        case feedError(sheet: Int, message: String)
        /// A scan of the chute ended with `sheets` sheets read (0 when the
        /// chute was empty); `pages` is the session's total.
        case batchFinished(sheets: Int, pages: Int)
        /// A raw page could not be written to the session folder (the disk
        /// is full): scanning stops, and nothing is saved.
        case rawPageNotWritten(String)
        /// The device thread ended and released the scanner.
        case released
        /// A line typed at the prompt (empty for Enter alone).
        case line(String)
        /// End of standard input (Ctrl+D).
        case endOfInput
        /// SIGINT (Ctrl+C).
        case interrupt
        /// SIGTERM or SIGHUP.
        case terminate
    }

    public enum Outcome: Equatable, Sendable {
        /// Save the pages, under `name` if one was typed.
        case finished(name: String?)
        case cancelled
        case failed(String)
    }

    public enum Effect: Equatable, Sendable {
        case status(String)
        case detail(String)
        case warning(String)
        /// Show the save prompt (no newline).
        case prompt(String)
        /// Open the scanner on a device thread.
        case startDevice
        /// Scan the chute now, as if the button had been pressed.
        case requestScan
        /// Pull in no further sheet; the sheet being read is finished.
        case stopFeed
        /// End the device thread after its current exchange.
        case stopDevice
        /// The session is over.
        case end(Outcome)
    }

    public static let savePrompt = "Save as (Enter for the proposed name, Up to edit it): "

    /// `--once`: scan the chute as soon as the scanner is ready, then finish.
    public let once: Bool
    /// `scan.finish_on_close`.
    public let finishOnClose: Bool
    /// Whether a person is at a terminal to answer the save prompt.
    public let interactive: Bool

    public private(set) var pages = 0
    public private(set) var deviceRunning = false
    public private(set) var connected = false
    public private(set) var feeding = false
    /// How the session will end, once the device thread is done.
    public private(set) var pending: Outcome?
    public private(set) var ended = false
    private var sheet = 0
    private var interruptsDuringFeed = 0
    private var feedFailed = false
    private var name: String?

    public init(once: Bool, finishOnClose: Bool, interactive: Bool) {
        self.once = once
        self.finishOnClose = finishOnClose
        self.interactive = interactive && !once
    }

    public mutating func handle(_ input: Input) -> [Effect] {
        guard !ended else { return [] }
        switch input {
        case .scannerArrived:
            guard !deviceRunning, pending == nil else { return [] }
            deviceRunning = true
            return [.startDevice]

        case let .scanner(event):
            return handle(event)

        case .batchStarted:
            feeding = true
            interruptsDuringFeed = 0
            feedFailed = false
            return []

        case let .sheetStarted(number, pages):
            sheet = number
            self.pages = pages
            return [.status("scanning, sheet \(number) (\(pages) pages)")]

        case let .feedError(sheet, message):
            feedFailed = true
            if once {
                settle(.failed("feed error on sheet \(sheet): \(message)"))
                return []
            }
            if pending != nil {
                return [.warning("feed error on sheet \(sheet): \(message). That sheet is discarded")]
            }
            return [.warning("feed error on sheet \(sheet): \(message). That sheet is discarded; "
                + "reload the stack from sheet \(sheet) and press Scan")]

        case let .rawPageNotWritten(message):
            settle(.failed("a raw page could not be written (\(message)), nothing saved"))
            return [.stopFeed]

        case let .batchFinished(sheets, pages):
            feeding = false
            self.pages = pages
            if once { settle(.finished(name: name)) }
            if pending != nil { return end() }
            var effects: [Effect]
            if feedFailed {
                effects = [.status("\(pages) pages so far.")]
            } else if interruptsDuringFeed > 0 {
                effects = [.status("feed stopped, \(pages) pages so far. Press Scan to continue, or save.")]
            } else if pages == 0 {
                effects = [.status("the chute is empty. Load paper and press Scan.")]
            } else if sheets == 0 {
                effects = [.status("the chute is empty, \(pages) pages so far. Load more and press Scan, or save.")]
            } else {
                effects = [.status("chute empty, \(pages) pages so far. Load more and press Scan, or save.")]
            }
            if interactive && pages > 0 { effects.append(.prompt(Self.savePrompt)) }
            return effects

        case .released:
            deviceRunning = false
            connected = false
            feeding = false
            guard let pending else { return [] }
            ended = true
            return [.end(pending)]

        case let .line(text):
            let typed = text.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty { name = typed }
            return finish()

        case .endOfInput, .terminate:
            return finish()

        case .interrupt:
            guard feeding else {
                settle(.cancelled)
                return end()
            }
            interruptsDuringFeed += 1
            // The sheet is read to its end; a scanner that stopped answering
            // is given up on within a bounded time.
            let limit = "if the scanner stops answering, at most \(Int(Acquisition.longestStop().rounded(.up))) s"
            if interruptsDuringFeed == 1 {
                return [.status("stopping the feed after this sheet (\(limit))"), .stopFeed]
            }
            settle(.cancelled)
            return [.status("cancelling after this sheet (\(limit))"), .stopFeed]
        }
    }

    private mutating func handle(_ event: ScannerEvent) -> [Effect] {
        switch event {
        case let .connected(model, uploaded, usbPower):
            connected = true
            var effects: [Effect] = [
                .status("\(model.isEmpty ? "ScanSnap S1300" : model) connected, firmware loaded"),
                .detail(uploaded ? "firmware uploaded" : "firmware was already loaded"),
                .detail(usbPower ? "power: USB bus" : "power: AC adapter"),
            ]
            if pending != nil { return effects }
            if once {
                effects += [.status("scanning the chute"), .requestScan]
            } else if pages > 0 {
                effects.append(.status("ready, \(pages) pages so far. Load paper and press Scan, or save."))
                if interactive { effects.append(.prompt(Self.savePrompt)) }
            } else {
                effects.append(.status("ready. Load paper and press Scan. Enter saves, Ctrl+C cancels."))
            }
            return effects
        case let .buttonPressed(paper):
            return paper || feeding ? [] : [.status("Scan pressed, but the chute is empty. Load paper and press Scan.")]
        case .paperLoaded: return [.status("paper in the chute")]
        case .paperRemoved: return [.status("chute empty")]
        case .coverOpened: return [.status("the cover is open; close it to continue")]
        case .coverClosed: return [.status("cover closed")]
        case .asleep: return [.detail("scanner asleep (it wakes on the next command)")]
        case .awake: return [.detail("scanner awake")]
        case .disconnected:
            var effects: [Effect]
            if feeding {
                feeding = false
                effects = [.warning("the chute closed while reading sheet \(sheet). That sheet is discarded")]
                settle(.finished(name: name))
            } else {
                let finishing = finishOnClose || once
                let saving = finishing && pages > 0 ? ", saving the \(pages) pages" : ""
                effects = [.status(connected ? "chute closed\(saving)" : "the scanner disconnected while connecting")]
                if finishing { settle(.finished(name: name)) }
            }
            connected = false
            if pending == nil { effects.append(.status("waiting for the scanner (open the chute to continue)")) }
            return effects
        case let .failed(error):
            feeding = false
            settle(.failed(error.description))
            return []
        case .stopped:
            return []
        }
    }

    /// Records how the session ends. A failure outranks a cancel, and a
    /// cancel outranks finishing; a later finish only updates the name.
    private mutating func settle(_ outcome: Outcome) {
        switch (pending, outcome) {
        case (nil, _), (.finished, _), (.cancelled, .failed): pending = outcome
        default: break
        }
    }

    /// Enter, Ctrl+D, a name, SIGTERM, SIGHUP: finish now while waiting, or
    /// once the chute runs empty while paper is feeding.
    private mutating func finish() -> [Effect] {
        if pending != nil {
            if case .finished = pending { pending = .finished(name: name) }
            return []
        }
        pending = .finished(name: name)
        if feeding { return [.status("finishing once the chute runs empty")] }
        return end()
    }

    /// Stops the device thread, whose release then ends the session, or
    /// ends it now if no device thread runs.
    private mutating func end() -> [Effect] {
        if deviceRunning { return [.stopDevice] }
        ended = true
        return [.end(pending!)]
    }
}
