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

/// Handlers for SIGINT, SIGTERM, and SIGHUP in place of their default
/// action, which ends the process, while installed. `remove` puts back the
/// handlers that were there before.
final class SignalHandlers: @unchecked Sendable {
    private var sources: [any DispatchSourceSignal] = []
    private var previous: [Int32: sig_t?] = [:]

    /// Calls `handler` with the signal's number, on a global queue.
    func install(_ handler: @escaping @Sendable (Int32) -> Void) {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            previous[number] = signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { handler(number) }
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
