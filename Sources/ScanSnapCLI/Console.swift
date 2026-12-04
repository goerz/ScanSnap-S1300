// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// Status lines on stderr, prefixed `scansnap:`, and the save prompt. While
/// the prompt is showing, a status line takes its place and the prompt is
/// shown again below it.
public final class Console: @unchecked Sendable {
    public enum Level: Int, Sendable { case quiet, normal, verbose }
    public let level: Level
    private let sink: any TextSink
    private let isTerminal: Bool
    private let lock = NSLock()
    private var prompt: String?
    /// A progress line is showing (on a terminal only).
    private var progressShown = false
    /// The session folder's log: lines wait until it is attached, and go
    /// nowhere once it is off.
    private enum Log {
        case pending([String])
        case attached(Int32)
        case off
    }
    private var log = Log.pending([])
    private let started = Date()
    private let timeFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    public init(level: Level, sink: any TextSink = StandardError.shared, isTerminal: Bool = isatty(2) != 0) {
        self.level = level
        self.sink = sink
        self.isTerminal = isTerminal
    }

    deinit {
        if case let .attached(fd) = log { close(fd) }
    }

    /// A normal status line; hidden by `-q`.
    public func status(_ message: String) {
        logged("scansnap: \(message)")
        if level != .quiet { line("scansnap: \(message)") }
    }

    /// Protocol and processing detail; shown with `-v`.
    public func detail(_ message: String) {
        logged("scansnap: \(message)")
        if level == .verbose { line("scansnap: \(message)") }
    }

    /// Always shown.
    public func warning(_ message: String) {
        logged("scansnap: warning: \(message)")
        line("scansnap: warning: \(message)")
    }

    /// Starts writing every message to `url` (`log.txt` in the session
    /// folder), whatever the verbosity: appended to, after `header`, which
    /// carries the time the run started, and the messages so far. A log
    /// that cannot be opened is left out; it never stops a run.
    public func attachLog(_ url: URL, header: String) {
        lock.withLock {
            guard case let .pending(lines) = log else { return }
            let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
            guard fd >= 0 else {
                log = .off
                return
            }
            log = .attached(fd)
            append(stamped(header, at: started) + lines.joined())
        }
    }

    /// Stops the log, as when its folder is removed.
    public func detachLog() {
        lock.withLock {
            if case let .attached(fd) = log { close(fd) }
            log = .off
        }
    }

    /// Ends the log with how the run ended: the error, if any, and the
    /// exit status.
    public func logEnd(status: Int32, message: String?) {
        if let message { logged("scansnap: \(message)") }
        logged("exit \(status)")
        detachLog()
    }

    /// A line for the log only.
    private func logged(_ text: String) {
        lock.withLock {
            switch log {
            case var .pending(lines):
                // A run that never gets a session folder keeps only the start.
                guard lines.count < 2000 else { return }
                lines.append(stamped(text, at: Date()))
                log = .pending(lines)
            case .attached:
                append(stamped(text, at: Date()))
            case .off:
                break
            }
        }
    }

    private func stamped(_ text: String, at date: Date) -> String {
        timeFormat.string(from: date) + " " + text + "\n"
    }

    /// Called with the lock held.
    private func append(_ text: String) {
        guard case let .attached(fd) = log else { return }
        let bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if written <= 0 { return }
            offset += written
        }
    }

    /// A line that the next one replaces, for progress: on a terminal
    /// only, and hidden by `-q`.
    public func progress(_ message: String) {
        guard level != .quiet, isTerminal else { return }
        lock.withLock {
            sink.write("\r\u{1b}[Kscansnap: \(message)")
            progressShown = true
        }
    }

    /// Takes the progress line away.
    public func endProgress() {
        lock.withLock {
            if progressShown { sink.write("\r\u{1b}[K") }
            progressShown = false
        }
    }

    /// Shows the save prompt, which stays the last line until answered.
    public func showPrompt(_ text: String) {
        logged("prompt: \(text.trimmingCharacters(in: .whitespaces))")
        lock.withLock {
            if prompt != nil { sink.write(isTerminal ? "\r\u{1b}[K" : "\n") }
            prompt = text
            sink.write(text)
        }
    }

    /// The prompt was answered. After Enter the terminal has already moved
    /// to a new line; after Ctrl+D (`endOfInput`) it has not.
    public func promptAnswered(endOfInput: Bool = false) {
        lock.withLock {
            if prompt != nil && endOfInput { sink.write("\n") }
            prompt = nil
        }
    }

    /// The session ended with the prompt unanswered (the chute closed): the
    /// prompt line goes away, so that nothing is printed after it.
    public func dismissPrompt() {
        lock.withLock {
            if prompt != nil { sink.write(isTerminal ? "\r\u{1b}[K" : "\n") }
            prompt = nil
        }
    }

    private func line(_ text: String) {
        lock.withLock {
            if progressShown {
                sink.write("\r\u{1b}[K")
                progressShown = false
            }
            if prompt != nil { sink.write(isTerminal ? "\r\u{1b}[K" : "\n") }
            sink.write(text + "\n")
            if let prompt { sink.write(prompt) }
        }
    }
}

/// The log in a session folder.
public enum SessionLog {
    public static let fileName = "log.txt"
}
