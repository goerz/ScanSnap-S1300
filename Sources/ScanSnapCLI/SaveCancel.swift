// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// Ctrl+C from the end of a session until the files are in place: once
/// armed, an interrupt cancels the save, which the saver asks about before
/// each page and each file it moves (`Saver.cancelled`). SIGTERM and SIGHUP
/// do not cancel: the save runs to its end.
final class SaveCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var interrupted = false

    init(armed: Bool = false) {
        self.armed = armed
    }

    func arm() { lock.withLock { armed = true } }

    func disarm() { lock.withLock { armed = false } }

    /// Forgets an interrupt, before a save is tried again under another
    /// name.
    func reset() { lock.withLock { interrupted = false } }

    /// Ctrl+C: cancels the save when armed.
    func interrupt() { lock.withLock { if armed { interrupted = true } } }

    var isCancelled: Bool { lock.withLock { interrupted } }

    /// For `Saver.cancelled`.
    var check: @Sendable () -> Bool { { [self] in isCancelled } }
}

/// The signal handlers of a save outside a session (`--reprocess`): SIGINT
/// cancels it, SIGTERM and SIGHUP are ignored until it ends.
final class SaveSignals: @unchecked Sendable {
    let cancel: SaveCancel
    private var sources: [any DispatchSourceSignal] = []
    private var previous: [Int32: sig_t?] = [:]

    init(_ cancel: SaveCancel) {
        self.cancel = cancel
    }

    func install() {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            previous[number] = signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            if number == SIGINT {
                source.setEventHandler { [cancel] in cancel.interrupt() }
            } else {
                source.setEventHandler {}
            }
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
}
