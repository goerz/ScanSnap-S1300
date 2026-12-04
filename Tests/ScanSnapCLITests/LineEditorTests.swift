// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCLI

private func decode(_ text: String) -> [TerminalKey] {
    var decoder = KeyDecoder()
    return decoder.decode(Array(text.utf8))
}

@Suite struct KeyDecoding {
    @Test func textAndControlKeys() {
        #expect(decode("abc\u{7f}\r") == [.text("abc"), .backspace, .enter])
        #expect(decode("\u{1}\u{5}\u{2}\u{6}\u{b}\u{15}\u{17}\u{19}\u{14}\u{4}")
            == [.home, .end, .left, .right, .killToEnd, .killToStart, .killWordBack, .yank, .transpose, .controlD])
        #expect(decode("Übung_日本.pdf") == [.text("Übung_日本.pdf")])
    }

    @Test func cursorKeysInTheirForms() {
        #expect(decode("\u{1b}[A\u{1b}[B\u{1b}[C\u{1b}[D") == [.up, .down, .right, .left])
        #expect(decode("\u{1b}OH\u{1b}OF\u{1b}[H\u{1b}[F\u{1b}[1~\u{1b}[4~\u{1b}[3~")
            == [.home, .end, .home, .end, .home, .end, .delete])
        #expect(decode("\u{1b}[1;3D\u{1b}[1;5C\u{1b}b\u{1b}f\u{1b}d\u{1b}\u{7f}")
            == [.wordLeft, .wordRight, .wordLeft, .wordRight, .killWordForward, .killWordBack])
    }

    @Test func mouseCursorReportAndPaste() {
        #expect(decode("\u{1b}[<0;12;40M\u{1b}[<0;12;40m") == [.click(column: 12, row: 40)])
        // Wheel and the right button are not clicks.
        #expect(decode("\u{1b}[<64;12;40M\u{1b}[<2;12;40M").isEmpty)
        #expect(decode("\u{1b}[40;7R") == [.cursorReport(row: 40, column: 7)])
        #expect(decode("\u{1b}[200~a\nb\u{1b}[201~") == [.pasteStart, .text("a"), .enter, .text("b"), .pasteEnd])
    }

    @Test func sequencesSplitAcrossReads() {
        var decoder = KeyDecoder()
        #expect(decoder.decode([0x1b]).isEmpty)
        #expect(decoder.isWaiting)
        #expect(decoder.decode(Array("[".utf8)).isEmpty)
        #expect(decoder.decode(Array("1;5".utf8)).isEmpty)
        #expect(decoder.decode(Array("D".utf8)) == [.wordLeft])
        let bytes = Array("é".utf8)
        #expect(decoder.decode([bytes[0]]).isEmpty)
        #expect(decoder.decode([bytes[1]]) == [.text("é")])
        // A lone ESC means nothing once the wait is over.
        #expect(decoder.decode([0x1b]).isEmpty)
        #expect(decoder.flush().isEmpty)
        #expect(decoder.decode(Array("x".utf8)) == [.text("x")])
    }
}

@Suite struct LineEditing {
    private func editor(_ text: String) -> LineEditor {
        var editor = LineEditor()
        _ = editor.apply(.text(text))
        return editor
    }

    @Test func movingAndEditingInTheMiddle() {
        var e = editor("2026-12_Letter.pdf")
        for _ in 0..<"_Letter.pdf".count { _ = e.apply(.left) }
        _ = e.apply(.backspace)
        _ = e.apply(.text("1"))
        #expect(e.text == "2026-11_Letter.pdf")
        _ = e.apply(.home)
        _ = e.apply(.delete)
        #expect(e.text == "026-11_Letter.pdf")
        _ = e.apply(.end)
        #expect(e.cursor == e.characters.count)
    }

    @Test func wordsAreSeparatedByPunctuation() {
        var e = editor("2026-11_Water_Bill.pdf")
        _ = e.apply(.wordLeft)
        #expect(e.cursor == "2026-11_Water_Bill.".count)
        _ = e.apply(.wordLeft)
        _ = e.apply(.killWordBack)
        #expect(e.text == "2026-11_Bill.pdf")
        _ = e.apply(.home)
        _ = e.apply(.wordRight)
        #expect(e.cursor == 4)
        _ = e.apply(.killWordForward)
        #expect(e.text == "2026_Bill.pdf")
        _ = e.apply(.yank)
        #expect(e.text == "2026-11_Bill.pdf")
    }

    @Test func killAndYank() {
        var e = editor("draft name")
        _ = e.apply(.wordLeft)
        _ = e.apply(.killToStart)
        #expect(e.text == "name")
        _ = e.apply(.end)
        _ = e.apply(.text(" "))
        _ = e.apply(.yank)
        #expect(e.text == "name draft ")
        _ = e.apply(.home)
        _ = e.apply(.killToEnd)
        #expect(e.text.isEmpty)
        _ = e.apply(.text("ba"))
        _ = e.apply(.transpose)
        #expect(e.text == "ab")
    }

    @Test func upRecallsTheProposalAndDownTheTypedText() {
        var e = editor("mine")
        #expect(e.apply(.up, proposal: nil) == .unchanged)
        _ = e.apply(.up, proposal: "2026-12-04_Letter.pdf")
        #expect(e.text == "2026-12-04_Letter.pdf")
        #expect(e.cursor == e.characters.count)
        _ = e.apply(.down)
        #expect(e.text == "mine")
    }

    @Test func enterAndControlD() {
        var e = editor("x")
        #expect(e.apply(.controlD) == .unchanged)
        _ = e.apply(.left)
        #expect(e.apply(.controlD) == .changed)
        #expect(e.apply(.controlD) == .endOfInput)
        _ = e.apply(.text("name"))
        #expect(e.apply(.enter) == .submit("name"))
        #expect(e.text.isEmpty)
    }

    @Test func theProposalFillsTheLineUntilAKeyChangesIt() {
        var e = LineEditor()
        e.fill("2026-12-04_Letter.pdf")
        _ = e.apply(.left)
        #expect(!e.edited)
        e.fill("2026-12-03_Letter.pdf")
        #expect(e.text == "2026-12-03_Letter.pdf")
        // Enter on the proposal gives an empty line, which saves under the
        // proposal as it stands then.
        #expect(e.apply(.enter, proposal: "2026-12-03_Letter.pdf") == .submit(""))
        e.fill("2026-12-03_Letter.pdf")
        _ = e.apply(.backspace)
        #expect(e.edited)
        e.fill("2026-12-05_Letter.pdf")
        #expect(e.text == "2026-12-03_Letter.pd")
        #expect(e.apply(.enter, proposal: "2026-12-05_Letter.pdf") == .submit("2026-12-03_Letter.pd"))
        // A cleared line saves under the proposal, too.
        e.fill("x.pdf")
        _ = e.apply(.killToStart)
        #expect(e.apply(.enter, proposal: "x.pdf") == .submit(""))
    }

    @Test func aPastedLineBreakDoesNotSubmit() {
        var e = LineEditor()
        _ = e.apply(.pasteStart)
        _ = e.apply(.text("a"))
        #expect(e.apply(.enter) == .unchanged)
        _ = e.apply(.text("b"))
        _ = e.apply(.pasteEnd)
        #expect(e.apply(.enter) == .submit("ab"))
    }
}

@Suite struct ConsoleLineEditor {
    private func console(columns: Int = 80) -> (Console, Capture) {
        let out = Capture()
        let console = Console(level: .normal, sink: out, isTerminal: true, columns: { columns })
        console.startEditing()
        return (console, out)
    }

    @Test func typingRedrawsThePromptLine() {
        let (console, out) = console()
        console.showPrompt("Save as: ")
        #expect(out.snapshot == "\u{1b}[?2004hSave as: \u{1b}[?1000h\u{1b}[?1006h")
        _ = console.type(.text("ab"))
        _ = console.type(.left)
        #expect(out.snapshot.hasSuffix("\r\u{1b}[JSave as: ab\r\u{1b}[JSave as: ab\r\u{1b}[10C"))
        // A status line goes above the prompt, which keeps the typed text.
        console.status("paper in the chute")
        #expect(out.snapshot.hasSuffix("\r\u{1b}[Jscansnap: paper in the chute\nSave as: ab\r\u{1b}[10C"))
        #expect(console.type(.enter) == .submit("ab"))
        #expect(out.snapshot.hasSuffix("\r\u{1b}[JSave as: ab\n\u{1b}[?1000l\u{1b}[?1006l"))
        // The answered prompt is not drawn again.
        console.promptAnswered()
        console.status("saved")
        #expect(out.snapshot.hasSuffix("\u{1b}[?1006lscansnap: saved\n"))
    }

    @Test func aLongLineWraps() {
        let (console, out) = console(columns: 10)
        console.showPrompt("Name: ")
        _ = console.type(.text("abcdefghij"))
        // 16 columns: the cursor is on the second row, after "j".
        #expect(out.snapshot.hasSuffix("Name: abcdefghij"))
        _ = console.type(.home)
        #expect(out.snapshot.hasSuffix("\u{1b}[1A\r\u{1b}[JName: abcdefghij\u{1b}[1A\r\u{1b}[6C"))
        _ = console.type(.text("1234"))
        // Exactly two rows: a line break puts the cursor on the third.
        _ = console.type(.end)
        #expect(out.snapshot.hasSuffix("Name: 1234abcdefghij\n"))
        _ = console.type(.text("x"))
        #expect(out.snapshot.hasSuffix("\u{1b}[2A\r\u{1b}[JName: 1234abcdefghijx"))
    }

    @Test func aClickMovesTheCursor() {
        let (console, out) = console(columns: 10)
        console.showPrompt("Name: ")
        _ = console.type(.text("abcdefghij"))
        _ = console.type(.click(column: 3, row: 20))
        #expect(out.snapshot.hasSuffix("\u{1b}[6n"))
        // The cursor, after "j", is on row 21: the prompt starts on row 20,
        // and column 3 of row 21 is "g" ("Name: abcd" fills row 20).
        _ = console.type(.click(column: 3, row: 21))
        #expect(console.type(.cursorReport(row: 21, column: 7)) == .changed)
        _ = console.type(.text("_"))
        #expect(console.type(.enter) == .submit("abcdef_ghij"))
        // A click on the prompt goes to the start, one after the end to
        // the end, and one on another row nowhere.
        console.showPrompt("Name: ")
        _ = console.type(.text("ab"))
        _ = console.type(.click(column: 2, row: 5))
        _ = console.type(.cursorReport(row: 5, column: 9))
        _ = console.type(.text(">"))
        _ = console.type(.click(column: 10, row: 5))
        _ = console.type(.cursorReport(row: 5, column: 8))
        _ = console.type(.text("<"))
        // ">ab<" fills the row, and the cursor is on the next one.
        _ = console.type(.click(column: 1, row: 3))
        #expect(console.type(.cursorReport(row: 5, column: 1)) == .unchanged)
        #expect(console.type(.enter) == .submit(">ab<"))
    }

    @Test func theProposedNameIsOnTheLine() {
        let (console, out) = console()
        console.propose("a.pdf")
        // Not drawn before the prompt shows.
        #expect(out.snapshot == "\u{1b}[?2004h")
        console.showPrompt(Console.editingPrompt)
        #expect(out.snapshot.hasSuffix("Save as: a.pdf\u{1b}[?1000h\u{1b}[?1006h"))
        console.propose("b.pdf")
        #expect(out.snapshot.hasSuffix("\r\u{1b}[JSave as: b.pdf"))
        _ = console.type(.text("x"))
        console.propose("c.pdf")
        #expect(out.snapshot.hasSuffix("Save as: b.pdfx"))
        #expect(console.type(.enter) == .submit("b.pdfx"))
        // Untouched, the line answers with the proposal: an empty line.
        console.showPrompt(Console.editingPrompt)
        #expect(out.snapshot.hasSuffix("Save as: c.pdf\u{1b}[?1000h\u{1b}[?1006h"))
        #expect(console.type(.enter) == .submit(""))
        // A retry shows the name that failed.
        console.showPrompt(Console.editingPrompt, fill: "missing/d.pdf")
        #expect(console.type(.enter) == .submit("missing/d.pdf"))
    }

    @Test func clicksWithoutAPromptAreIgnored() {
        let (console, out) = console()
        _ = console.type(.click(column: 1, row: 1))
        #expect(!out.snapshot.contains("\u{1b}[6n"))
    }

    @Test func stoppingTurnsTheModesOff() {
        let (console, out) = console()
        console.showPrompt("Save as: ")
        _ = console.type(.text("x"))
        console.stopEditing()
        #expect(out.snapshot.hasSuffix("\r\u{1b}[J" + Console.terminalModesOff + "Save as: "))
        #expect(console.type(.text("y")) == .unchanged)
    }
}
