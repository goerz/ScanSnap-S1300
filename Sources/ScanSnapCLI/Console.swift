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

    public init(level: Level, sink: any TextSink = StandardError.shared, isTerminal: Bool = isatty(2) != 0) {
        self.level = level
        self.sink = sink
        self.isTerminal = isTerminal
    }

    /// A normal status line; hidden by `-q`.
    public func status(_ message: String) {
        if level != .quiet { line("scansnap: \(message)") }
    }

    /// Protocol and processing detail; shown with `-v`.
    public func detail(_ message: String) {
        if level == .verbose { line("scansnap: \(message)") }
    }

    /// Always shown.
    public func warning(_ message: String) {
        line("scansnap: warning: \(message)")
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
