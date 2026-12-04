// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// A key, or another input, read from a terminal in raw mode.
enum TerminalKey: Equatable, Sendable {
    /// Printable characters, typed or pasted.
    case text(String)
    case enter
    case backspace, delete
    case left, right, home, end, up, down
    case wordLeft, wordRight
    case killToEnd, killToStart, killWordBack, killWordForward
    case yank, transpose
    /// Ctrl+D: the end of input on an empty line, Delete otherwise.
    case controlD
    /// A press of the left mouse button, at a 1-based column and row.
    case click(column: Int, row: Int)
    /// The terminal's answer to a cursor position query, 1-based.
    case cursorReport(row: Int, column: Int)
    /// Bracketed paste: what comes between these was pasted.
    case pasteStart, pasteEnd
    case ignored
}

/// Turns the bytes from a terminal into keys: UTF-8 text, control keys, and
/// the escape sequences of xterm-like terminals (cursor keys in their CSI
/// and SS3 forms, Alt+key as ESC and the key, SGR mouse reports, cursor
/// position reports, bracketed paste).
struct KeyDecoder {
    private var pending: [UInt8] = []

    /// Bytes are held that may still become a longer sequence, such as a
    /// lone ESC. After a short wait, `flush` gives them up.
    var isWaiting: Bool { !pending.isEmpty }

    mutating func decode(_ bytes: [UInt8]) -> [TerminalKey] {
        pending += bytes
        var keys: [TerminalKey] = []
        var i = 0
        while i < pending.count {
            guard let (key, length) = Self.key(at: i, in: pending) else { break }
            if case let .text(new) = key, case let .text(old)? = keys.last {
                keys[keys.count - 1] = .text(old + new)
            } else if key != .ignored {
                keys.append(key)
            }
            i += length
        }
        pending.removeFirst(i)
        return keys
    }

    /// Gives up the bytes held: a lone ESC, or an incomplete sequence,
    /// means nothing.
    mutating func flush() -> [TerminalKey] {
        pending = []
        return []
    }

    /// The key that starts at `i`, and its length in bytes; nil when the
    /// bytes so far are the start of a longer sequence.
    private static func key(at i: Int, in bytes: [UInt8]) -> (TerminalKey, Int)? {
        let byte = bytes[i]
        switch byte {
        case 0x1b: return escape(at: i, in: bytes)
        case 0x01: return (.home, 1)
        case 0x02: return (.left, 1)
        case 0x04: return (.controlD, 1)
        case 0x05: return (.end, 1)
        case 0x06: return (.right, 1)
        case 0x08, 0x7f: return (.backspace, 1)
        case 0x0a, 0x0d: return (.enter, 1)
        case 0x0b: return (.killToEnd, 1)
        case 0x0e: return (.down, 1)
        case 0x10: return (.up, 1)
        case 0x14: return (.transpose, 1)
        case 0x15: return (.killToStart, 1)
        case 0x17: return (.killWordBack, 1)
        case 0x19: return (.yank, 1)
        case ..<0x20: return (.ignored, 1)
        case ..<0x80: return (.text(String(UnicodeScalar(byte))), 1)
        default: return utf8(at: i, in: bytes)
        }
    }

    private static func utf8(at i: Int, in bytes: [UInt8]) -> (TerminalKey, Int)? {
        let byte = bytes[i]
        let length = switch byte {
        case 0xc2...0xdf: 2
        case 0xe0...0xef: 3
        case 0xf0...0xf4: 4
        default: 0
        }
        guard length > 0 else { return (.ignored, 1) }
        guard i + length <= bytes.count else { return nil }
        guard let text = String(validating: bytes[i..<(i + length)], as: UTF8.self) else { return (.ignored, 1) }
        return (.text(text), length)
    }

    private static func escape(at i: Int, in bytes: [UInt8]) -> (TerminalKey, Int)? {
        guard i + 1 < bytes.count else { return nil }
        switch bytes[i + 1] {
        case UInt8(ascii: "["):
            var end = i + 2
            while end < bytes.count, !(0x40...0x7e).contains(bytes[end]) { end += 1 }
            guard end < bytes.count else {
                // A sequence this long is not one this decoder knows.
                return end - i > 32 ? (.ignored, end - i) : nil
            }
            let parameters = String(decoding: bytes[(i + 2)..<end], as: UTF8.self)
            return (csi(parameters, final: bytes[end]), end - i + 1)
        case UInt8(ascii: "O"):
            guard i + 2 < bytes.count else { return nil }
            let key: TerminalKey = switch bytes[i + 2] {
            case UInt8(ascii: "A"): .up
            case UInt8(ascii: "B"): .down
            case UInt8(ascii: "C"): .right
            case UInt8(ascii: "D"): .left
            case UInt8(ascii: "H"): .home
            case UInt8(ascii: "F"): .end
            default: .ignored
            }
            return (key, 3)
        case UInt8(ascii: "b"), UInt8(ascii: "B"): return (.wordLeft, 2)
        case UInt8(ascii: "f"), UInt8(ascii: "F"): return (.wordRight, 2)
        case UInt8(ascii: "d"), UInt8(ascii: "D"): return (.killWordForward, 2)
        case 0x7f, 0x08: return (.killWordBack, 2)
        case 0x1b: return (.ignored, 1)
        case 0x20..<0x7f: return (.ignored, 2)
        default: return (.ignored, 1)
        }
    }

    private static func csi(_ parameters: String, final: UInt8) -> TerminalKey {
        let numbers = { (text: Substring) in text.split(separator: ";").map { Int($0) ?? 0 } }
        switch final {
        case UInt8(ascii: "M") where parameters.hasPrefix("<"):
            let values = numbers(parameters.dropFirst())
            guard values.count == 3 else { return .ignored }
            // The left button, with any modifier, and no motion or wheel.
            return values[0] & ~0b11100 == 0 ? .click(column: values[1], row: values[2]) : .ignored
        case UInt8(ascii: "R"):
            let values = numbers(Substring(parameters))
            return values.count == 2 ? .cursorReport(row: values[0], column: values[1]) : .ignored
        case UInt8(ascii: "~"):
            switch numbers(Substring(parameters)).first {
            case 1, 7: return .home
            case 4, 8: return .end
            case 3: return .delete
            case 200: return .pasteStart
            case 201: return .pasteEnd
            default: return .ignored
            }
        case UInt8(ascii: "A"): return .up
        case UInt8(ascii: "B"): return .down
        case UInt8(ascii: "C"), UInt8(ascii: "D"):
            // `1;3C` is Alt+Right, `1;5C` Ctrl+Right: a word at a time.
            let values = numbers(Substring(parameters))
            let modifiers = values.count == 2 ? values[1] - 1 : 0
            let byWord = modifiers & 0b110 != 0
            if final == UInt8(ascii: "C") { return byWord ? .wordRight : .right }
            return byWord ? .wordLeft : .left
        case UInt8(ascii: "H"): return .home
        case UInt8(ascii: "F"): return .end
        default: return .ignored
        }
    }
}

/// The line being typed: its characters, the cursor, and the keys that
/// change them, as in the Emacs keys of a shell.
struct LineEditor: Equatable, Sendable {
    private(set) var characters: [Character] = []
    /// Before which character the cursor stands; `characters.count` is the end.
    private(set) var cursor = 0
    /// What Ctrl+K, Ctrl+U, Ctrl+W, and Alt+D took, for Ctrl+Y.
    private var killed: [Character] = []
    /// What was typed before Up put the proposed name in its place, for Down.
    private var stash: [Character]?
    /// Inside a bracketed paste: line breaks are dropped, not Enter.
    private var pasting = false
    /// A key has changed the line since it was filled or last cleared.
    private(set) var edited = false

    enum Outcome: Equatable {
        case unchanged, changed
        case submit(String)
        case endOfInput
    }

    var text: String { String(characters) }
    var isEmpty: Bool { characters.isEmpty }

    /// Puts `text` on the line, with the cursor at its end, unless a key
    /// has changed the line.
    mutating func fill(_ text: String?) {
        guard !edited else { return }
        characters = Array(text ?? "")
        cursor = characters.count
        stash = nil
    }

    /// Empties the line; what Ctrl+Y inserts stays.
    mutating func clear() {
        characters = []
        cursor = 0
        stash = nil
        pasting = false
        edited = false
    }

    /// Applies a key. `proposal` is the proposed name: Up puts it on the
    /// line, and Enter on a line that holds it gives an empty line, which
    /// saves under the proposal as it stands when the pages are saved.
    mutating func apply(_ key: TerminalKey, proposal: String? = nil) -> Outcome {
        let before = self
        switch key {
        case let .text(text):
            let typed = Array(text)
            characters.insert(contentsOf: typed, at: cursor)
            cursor += typed.count
        case .enter:
            if pasting { return .unchanged }
            let line = text == proposal ? "" : text
            clear()
            return .submit(line)
        case .controlD:
            if characters.isEmpty { return .endOfInput }
            if cursor < characters.count { characters.remove(at: cursor) }
        case .backspace:
            if cursor > 0 {
                characters.remove(at: cursor - 1)
                cursor -= 1
            }
        case .delete:
            if cursor < characters.count { characters.remove(at: cursor) }
        case .left: cursor = max(0, cursor - 1)
        case .right: cursor = min(characters.count, cursor + 1)
        case .home: cursor = 0
        case .end: cursor = characters.count
        case .wordLeft: cursor = wordStart(before: cursor)
        case .wordRight: cursor = wordEnd(after: cursor)
        case .killToEnd:
            kill(cursor..<characters.count)
        case .killToStart:
            kill(0..<cursor)
            cursor = 0
        case .killWordBack:
            let start = wordStart(before: cursor)
            kill(start..<cursor)
            cursor = start
        case .killWordForward:
            kill(cursor..<wordEnd(after: cursor))
        case .yank:
            characters.insert(contentsOf: killed, at: cursor)
            cursor += killed.count
        case .transpose:
            guard characters.count >= 2, cursor > 0 else { break }
            let at = min(cursor, characters.count - 1)
            characters.swapAt(at - 1, at)
            cursor = at + 1
        case .up:
            guard let proposal, Array(proposal) != characters else { break }
            if stash == nil { stash = characters }
            characters = Array(proposal)
            cursor = characters.count
        case .down:
            guard let typed = stash else { break }
            stash = nil
            characters = typed
            cursor = characters.count
        case .pasteStart: pasting = true
        case .pasteEnd: pasting = false
        case .click, .cursorReport, .ignored:
            break
        }
        if characters != before.characters { edited = true }
        return self == before ? .unchanged : .changed
    }

    /// Puts the cursor before character `index`, within the line.
    mutating func moveCursor(to index: Int) {
        cursor = min(max(0, index), characters.count)
    }

    private mutating func kill(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        killed = Array(characters[range])
        characters.removeSubrange(range)
    }

    /// Letters and digits make words; `_`, `-`, `.`, and spaces separate
    /// them, so that Alt+B steps through `2026-11_Water_Bill.pdf` by parts.
    private func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    private func wordStart(before index: Int) -> Int {
        var i = index
        while i > 0, !isWord(characters[i - 1]) { i -= 1 }
        while i > 0, isWord(characters[i - 1]) { i -= 1 }
        return i
    }

    private func wordEnd(after index: Int) -> Int {
        var i = index
        while i < characters.count, !isWord(characters[i]) { i += 1 }
        while i < characters.count, isWord(characters[i]) { i += 1 }
        return i
    }
}

/// How many terminal columns text takes: two for East Asian wide
/// characters and most emoji, one for everything else.
enum DisplayWidth {
    static func of(_ text: some Sequence<Character>) -> Int {
        text.reduce(0) { $0 + of($1) }
    }

    static func of(_ c: Character) -> Int {
        guard let scalar = c.unicodeScalars.first?.value else { return 0 }
        switch scalar {
        case 0x1100...0x115f, 0x2e80...0x303e, 0x3041...0x33ff, 0x3400...0x4dbf, 0x4e00...0x9fff,
             0xa000...0xa4cf, 0xac00...0xd7a3, 0xf900...0xfaff, 0xfe30...0xfe4f, 0xff00...0xff60,
             0xffe0...0xffe6, 0x1f300...0x1f64f, 0x1f900...0x1f9ff, 0x20000...0x3fffd:
            return 2
        default:
            return 1
        }
    }
}

/// The terminal on stdin in the mode the line editor needs: no line
/// buffering and no echo, so that each key arrives as it is pressed. Ctrl+C
/// still sends SIGINT; Ctrl+Z is off, since a stopped session would leave
/// the terminal in this mode. The mode, and the mouse reporting and
/// bracketed paste that the console turns on, end when `restore` is called
/// or the process exits.
enum RawTerminal {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var saved: termios?
    nonisolated(unsafe) private static var registered = false

    /// Whether the terminal is now in raw mode.
    static func enter() -> Bool {
        lock.withLock {
            if saved != nil { return true }
            var original = termios()
            guard tcgetattr(STDIN_FILENO, &original) == 0 else { return false }
            var raw = original
            raw.c_lflag &= ~tcflag_t(ICANON | ECHO | IEXTEN)
            raw.c_iflag &= ~tcflag_t(IXON)
            withUnsafeMutableBytes(of: &raw.c_cc) { cc in
                cc[Int(VMIN)] = 1
                cc[Int(VTIME)] = 0
                cc[Int(VSUSP)] = 0xff  // _POSIX_VDISABLE
                cc[Int(VDSUSP)] = 0xff  // _POSIX_VDISABLE
            }
            guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else { return false }
            saved = original
            if !registered {
                registered = true
                atexit { RawTerminal.restore() }
            }
            return true
        }
    }

    static func restore() {
        lock.withLock {
            guard var original = saved else { return }
            DescriptorWriter.write(Console.terminalModesOff, to: STDERR_FILENO)
            tcsetattr(STDIN_FILENO, TCSANOW, &original)
            saved = nil
        }
    }
}
