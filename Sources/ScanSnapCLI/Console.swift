// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// Status lines on stderr, prefixed `scansnap:`, and the save prompt. While
/// the prompt is showing, a status line takes its place and the prompt is
/// shown again below it.
///
/// While the session reads keys itself (`startEditing`), the console also
/// draws the line being typed, after the prompt, and moves the cursor
/// within it; a line longer than the terminal is wide wraps.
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
    /// The terminal's width, for a typed line that wraps.
    private let columns: @Sendable () -> Int
    /// The line editor, while the session reads keys itself.
    private var editor: LineEditor?
    /// How many rows below the first row of the prompt the cursor stands,
    /// while the prompt or a typed line is drawn.
    private var cursorRow: Int?
    private var mouseReporting = false
    /// A click waiting for the cursor position, which says where the line is.
    private var click: (column: Int, row: Int)?
    /// The proposed name, which fills the line after the prompt.
    private var proposal: String?
    private let timeFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    public init(level: Level, sink: any TextSink = StandardError.shared, isTerminal: Bool = isatty(2) != 0,
                columns: @escaping @Sendable () -> Int = Console.terminalColumns) {
        self.level = level
        self.sink = sink
        self.isTerminal = isTerminal
        self.columns = columns
    }

    /// Whether status lines go to a terminal, where the console can draw a
    /// line being edited.
    var drawsOnTerminal: Bool { isTerminal }

    /// The width of the terminal on stderr; 80 when it is unknown.
    public static func terminalColumns() -> Int {
        var size = winsize()
        guard ioctl(STDERR_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 else { return 80 }
        return Int(size.ws_col)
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

    /// The save prompt while the line is edited: the proposed name is on
    /// the line already.
    static let editingPrompt = "Save as: "

    /// Shows the save prompt, which stays the last line until answered.
    /// While the line is edited, `fill`, or else the proposed name, is put
    /// on it, unless something was typed.
    public func showPrompt(_ text: String, fill: String? = nil) {
        logged("prompt: \(text.trimmingCharacters(in: .whitespaces))")
        lock.withLock {
            if editor != nil {
                eraseLine()
                prompt = text
                editor?.fill(fill ?? proposal)
                drawLine()
                setMouseReporting(true)
                return
            }
            if prompt != nil { sink.write(isTerminal ? "\r\u{1b}[K" : "\n") }
            prompt = text
            sink.write(text)
        }
    }

    /// The prompt was answered. After Enter the terminal has already moved
    /// to a new line; after Ctrl+D (`endOfInput`) it has not.
    public func promptAnswered(endOfInput: Bool = false) {
        lock.withLock {
            if editor != nil {
                if prompt != nil { finishLine() }
                return
            }
            if prompt != nil && endOfInput { sink.write("\n") }
            prompt = nil
        }
    }

    /// The session ended with the prompt unanswered (the chute closed): the
    /// prompt line goes away, so that nothing is printed after it.
    public func dismissPrompt() {
        lock.withLock {
            if editor != nil {
                eraseLine()
                editor?.clear()
                prompt = nil
                setMouseReporting(false)
                return
            }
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
            if editor != nil {
                eraseLine()
                sink.write(text + "\n")
                drawLine()
                return
            }
            if prompt != nil { sink.write(isTerminal ? "\r\u{1b}[K" : "\n") }
            sink.write(text + "\n")
            if let prompt { sink.write(prompt) }
        }
    }

    // MARK: The line editor

    /// Whether the session reads keys and the console draws the line.
    var isEditing: Bool { lock.withLock { editor != nil } }

    /// The proposed name changed: while the prompt shows and nothing was
    /// typed, the line shows the new one.
    func propose(_ name: String?) {
        lock.withLock {
            proposal = name
            guard var editor, prompt != nil, !editor.edited, editor.text != (name ?? "") else { return }
            editor.fill(name)
            self.editor = editor
            eraseLine()
            drawLine()
        }
    }

    /// What turns the terminal modes of the line editor off: mouse
    /// reporting and bracketed paste.
    static let terminalModesOff = "\u{1b}[?1000l\u{1b}[?1006l\u{1b}[?2004l"

    /// From now on the session reads keys itself, and the console draws
    /// what is typed. Turns bracketed paste on, so that a pasted line break
    /// does not save.
    func startEditing() {
        lock.withLock {
            guard editor == nil else { return }
            editor = LineEditor()
            sink.write("\u{1b}[?2004h")
            if prompt != nil {
                // The prompt was written without the editor: it is the
                // last line, with the cursor at its end.
                cursorRow = (DisplayWidth.of(prompt ?? "") - 1) / max(1, columns())
                eraseLine()
                drawLine()
                setMouseReporting(true)
            }
        }
    }

    /// The session no longer reads keys: the typed line goes away, and the
    /// terminal modes are turned off.
    func stopEditing() {
        lock.withLock {
            guard editor != nil else { return }
            eraseLine()
            editor = nil
            mouseReporting = false
            sink.write(Self.terminalModesOff)
            if let prompt { sink.write(prompt) }
        }
    }

    /// Applies a key to the typed line and redraws it. Enter gives the line
    /// as `.submit` (empty for the proposed name), and the cursor moves to
    /// the next line; Ctrl+D on an empty line gives `.endOfInput`.
    func type(_ key: TerminalKey) -> LineEditor.Outcome {
        lock.withLock {
            guard var editor else { return .unchanged }
            switch key {
            case let .click(column, row):
                // Where the line stands on the screen is known from the
                // cursor position, which the terminal reports next.
                guard prompt != nil, cursorRow != nil else { return .unchanged }
                click = (column, row)
                sink.write("\u{1b}[6n")
                return .unchanged
            case let .cursorReport(row, column):
                guard let click, let index = index(of: click, cursorAt: (row, column)) else { return .unchanged }
                self.click = nil
                editor.moveCursor(to: index)
                self.editor = editor
                eraseLine()
                drawLine()
                return .changed
            default:
                break
            }
            let outcome = editor.apply(key, proposal: proposal)
            switch outcome {
            case .unchanged:
                break
            case .changed:
                self.editor = editor
                eraseLine()
                drawLine()
            case .submit, .endOfInput:
                // The line stays on the screen as it was typed; the editor
                // keeps what Ctrl+Y would insert.
                finishLine()
                self.editor = editor
            }
            return outcome
        }
    }

    /// Called with the lock held: the prompt and the typed line stay as
    /// they are, with the cursor moved to the line below; the editor
    /// starts a new line.
    private func finishLine() {
        if cursorRow != nil {
            let typed = editor?.characters ?? []
            editor?.moveCursor(to: typed.count)
            eraseLine()
            drawLine()
            let end = DisplayWidth.of(prompt ?? "") + DisplayWidth.of(typed)
            // At the end of a full row the cursor is on the next row already.
            if end == 0 || end % max(1, columns()) != 0 { sink.write("\n") }
            cursorRow = nil
        }
        editor?.clear()
        prompt = nil
        setMouseReporting(false)
    }

    /// Called with the lock held: takes the prompt and the typed line off
    /// the screen, leaving the cursor where the prompt started.
    private func eraseLine() {
        guard let row = cursorRow else { return }
        if row > 0 { sink.write("\u{1b}[\(row)A") }
        sink.write("\r\u{1b}[J")
        cursorRow = nil
    }

    /// Called with the lock held, after `eraseLine`: draws the prompt and
    /// the typed line, and puts the cursor where the editor has it.
    private func drawLine() {
        guard let editor, prompt != nil || !editor.isEmpty else { return }
        let promptText = prompt ?? ""
        sink.write(promptText + editor.text)
        let width = max(1, columns())
        let start = DisplayWidth.of(promptText)
        let end = start + DisplayWidth.of(editor.characters)
        // After a full row the terminal waits to wrap; a line break moves
        // the cursor to the next row, as it would for the next character.
        if end > 0 && end % width == 0 { sink.write("\n") }
        let at = start + DisplayWidth.of(editor.characters[..<editor.cursor])
        let (row, column) = (at / width, at % width)
        if at != end {
            if end / width > row { sink.write("\u{1b}[\(end / width - row)A") }
            sink.write("\r")
            if column > 0 { sink.write("\u{1b}[\(column)C") }
        }
        cursorRow = row
    }

    /// Called with the lock held: the index in the typed line that a click
    /// at `click` points to, from where the cursor stands on the screen
    /// (1-based); nil for a click outside the line.
    private func index(of click: (column: Int, row: Int), cursorAt cursor: (row: Int, column: Int)) -> Int? {
        guard let editor, let cursorRow else { return nil }
        let width = max(1, columns())
        let start = DisplayWidth.of(prompt ?? "")
        let rows = (start + DisplayWidth.of(editor.characters)) / width + 1
        let offset = click.row - (cursor.row - cursorRow)
        guard (0..<rows).contains(offset) else { return nil }
        let target = offset * width + click.column - 1
        var at = start
        for (i, c) in editor.characters.enumerated() {
            let w = DisplayWidth.of(c)
            if target < at + w { return i }
            at += w
        }
        return editor.characters.count
    }

    /// Called with the lock held. Mouse reporting is on only while the
    /// prompt shows: it lets a click move the cursor, and takes text
    /// selection and the scroll wheel from the terminal (Shift gives them
    /// back in most terminals).
    private func setMouseReporting(_ on: Bool) {
        guard on != mouseReporting else { return }
        mouseReporting = on
        sink.write(on ? "\u{1b}[?1000h\u{1b}[?1006h" : "\u{1b}[?1000l\u{1b}[?1006l")
    }
}

/// The log in a session folder.
public enum SessionLog {
    public static let fileName = "log.txt"
}
