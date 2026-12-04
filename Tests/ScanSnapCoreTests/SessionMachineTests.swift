// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Testing
@testable import ScanSnapCore

/// A machine with a connected scanner, waiting for the button.
private func waiting(pages: Int = 0, once: Bool = false, finishOnClose: Bool = true,
                     interactive: Bool = true) -> SessionMachine {
    var m = SessionMachine(once: once, finishOnClose: finishOnClose, interactive: interactive)
    _ = m.handle(.scannerArrived)
    _ = m.handle(.scanner(.connected(model: "ScanSnap S1300", firmwareUploaded: true, usbPower: false)))
    if pages > 0 {
        _ = m.handle(.batchStarted)
        _ = m.handle(.sheetStarted(number: 1, pages: 0))
        _ = m.handle(.batchFinished(sheets: pages / 2, pages: pages))
    }
    return m
}

/// A machine reading sheet 2 of a stack.
private func feeding(once: Bool = false) -> SessionMachine {
    var m = waiting(once: once)
    _ = m.handle(.batchStarted)
    _ = m.handle(.sheetStarted(number: 1, pages: 0))
    _ = m.handle(.sheetStarted(number: 2, pages: 2))
    return m
}

private func ends(_ effects: [SessionMachine.Effect]) -> SessionMachine.Outcome? {
    for case let .end(outcome) in effects { return outcome }
    return nil
}

@Suite struct SessionTransitions {
    @Test func connectStartsTheDeviceOnce() {
        var m = SessionMachine(once: false, finishOnClose: true, interactive: true)
        #expect(m.handle(.scannerArrived) == [.startDevice])
        #expect(m.handle(.scannerArrived) == [])
        let effects = m.handle(.scanner(.connected(model: "", firmwareUploaded: false, usbPower: true)))
        #expect(effects == [
            .status("ScanSnap S1300 connected, firmware loaded"),
            .detail("firmware was already loaded"),
            .detail("power: USB bus"),
            .status("ready. Load paper and press Scan. Enter saves, Ctrl+C cancels."),
        ])
    }

    @Test func onceScansAtConnectAndFinishesAfterTheBatch() {
        var m = SessionMachine(once: true, finishOnClose: true, interactive: true)
        _ = m.handle(.scannerArrived)
        let effects = m.handle(.scanner(.connected(model: "S", firmwareUploaded: true, usbPower: false)))
        #expect(effects.suffix(2) == [.status("scanning the chute"), .requestScan])
        _ = m.handle(.batchStarted)
        #expect(m.handle(.batchFinished(sheets: 2, pages: 4)) == [.stopDevice])
        #expect(m.handle(.released) == [.end(.finished(name: nil))])
        #expect(m.handle(.interrupt) == [])
    }

    @Test func batchEndShowsTheCountAndThePrompt() {
        var m = waiting()
        _ = m.handle(.batchStarted)
        _ = m.handle(.sheetStarted(number: 1, pages: 0))
        #expect(m.handle(.batchFinished(sheets: 3, pages: 6)) == [
            .status("chute empty, 6 pages so far. Load more and press Scan, or save."),
            .prompt(SessionMachine.savePrompt),
        ])
        _ = m.handle(.batchStarted)
        #expect(m.handle(.batchFinished(sheets: 0, pages: 6)) == [
            .status("the chute is empty, 6 pages so far. Load more and press Scan, or save."),
            .prompt(SessionMachine.savePrompt),
        ])
    }

    @Test func noPromptWithoutPagesOrTerminal() {
        var m = waiting()
        _ = m.handle(.batchStarted)
        #expect(m.handle(.batchFinished(sheets: 0, pages: 0)) == [.status("the chute is empty. Load paper and press Scan.")])
        var script = waiting(interactive: false)
        _ = script.handle(.batchStarted)
        #expect(!script.handle(.batchFinished(sheets: 1, pages: 2)).contains(.prompt(SessionMachine.savePrompt)))
    }

    @Test func buttonWithEmptyChuteIsReported() {
        var m = waiting()
        #expect(m.handle(.scanner(.buttonPressed(paperInHopper: false))) == [
            .status("Scan pressed, but the chute is empty. Load paper and press Scan."),
        ])
        #expect(m.handle(.scanner(.buttonPressed(paperInHopper: true))) == [])
    }

    // Enter, Ctrl+D, a name, SIGTERM, SIGHUP while waiting: finish.

    @Test(arguments: [SessionMachine.Input.line(""), .endOfInput, .terminate])
    func finishWhileWaiting(_ input: SessionMachine.Input) {
        var m = waiting(pages: 4)
        #expect(m.handle(input) == [.stopDevice])
        #expect(m.handle(.released) == [.end(.finished(name: nil))])
    }

    @Test func aTypedNameIsKept() {
        var m = waiting(pages: 2)
        #expect(m.handle(.line("  Tax return 2026.pdf ")) == [.stopDevice])
        #expect(m.handle(.released) == [.end(.finished(name: "Tax return 2026.pdf"))])
    }

    @Test func finishWithoutAScanner() {
        var m = SessionMachine(once: false, finishOnClose: true, interactive: true)
        #expect(m.handle(.endOfInput) == [.end(.finished(name: nil))])
        var n = SessionMachine(once: false, finishOnClose: true, interactive: true)
        #expect(n.handle(.interrupt) == [.end(.cancelled)])
    }

    // The same while paper is feeding: finish once the chute runs empty.

    @Test(arguments: [SessionMachine.Input.line("letter"), .endOfInput, .terminate])
    func finishWhileFeeding(_ input: SessionMachine.Input) {
        var m = feeding()
        #expect(m.handle(input) == [.status("finishing once the chute runs empty")])
        #expect(m.handle(.sheetStarted(number: 3, pages: 4)) == [.status("scanning, sheet 3 (4 pages)")])
        #expect(m.handle(.batchFinished(sheets: 3, pages: 6)) == [.stopDevice])
        let name: String? = input == .line("letter") ? "letter" : nil
        #expect(m.handle(.released) == [.end(.finished(name: name))])
    }

    @Test func aNameTypedAfterEnterReplacesNoName() {
        var m = feeding()
        _ = m.handle(.terminate)
        #expect(m.handle(.line("receipt")) == [])
        _ = m.handle(.batchFinished(sheets: 2, pages: 4))
        #expect(m.handle(.released) == [.end(.finished(name: "receipt"))])
    }

    // Ctrl+C.

    @Test func interruptWhileWaitingCancels() {
        var m = waiting(pages: 4)
        #expect(m.handle(.interrupt) == [.stopDevice])
        #expect(m.handle(.released) == [.end(.cancelled)])
    }

    @Test func interruptWhileFeedingStopsTheFeedAndGoesBackToWaiting() {
        var m = feeding()
        #expect(m.handle(.interrupt) == [.status("stopping the feed after this sheet (if the scanner stops answering, at most 36 s)"), .stopFeed])
        #expect(m.handle(.batchFinished(sheets: 2, pages: 4)) == [
            .status("feed stopped, 4 pages so far. Press Scan to continue, or save."),
            .prompt(SessionMachine.savePrompt),
        ])
        #expect(m.pending == nil && !m.feeding)
        // The next feed starts with a clean count.
        _ = m.handle(.batchStarted)
        #expect(m.handle(.interrupt) == [.status("stopping the feed after this sheet (if the scanner stops answering, at most 36 s)"), .stopFeed])
    }

    @Test func secondInterruptDuringAFeedCancelsAfterTheSheet() {
        var m = feeding()
        _ = m.handle(.interrupt)
        #expect(m.handle(.interrupt) == [.status("cancelling after this sheet (if the scanner stops answering, at most 36 s)"), .stopFeed])
        #expect(m.handle(.batchFinished(sheets: 2, pages: 4)) == [.stopDevice])
        #expect(m.handle(.released) == [.end(.cancelled)])
    }

    @Test func interruptOutranksAPendingFinish() {
        var m = feeding()
        _ = m.handle(.endOfInput)
        _ = m.handle(.interrupt)
        _ = m.handle(.interrupt)
        _ = m.handle(.batchFinished(sheets: 2, pages: 4))
        #expect(m.handle(.released) == [.end(.cancelled)])
    }

    // The chute.

    @Test func closingTheChuteWhileWaitingFinishes() {
        var m = waiting(pages: 2)
        #expect(m.handle(.scanner(.disconnected)) == [.status("chute closed, saving the 2 pages")])
        #expect(m.handle(.released) == [.end(.finished(name: nil))])
    }

    @Test func closingTheChuteWithoutFinishOnCloseWaitsAndReconnects() {
        var m = waiting(pages: 2, finishOnClose: false)
        #expect(m.handle(.scanner(.disconnected)) == [
            .status("chute closed"),
            .status("waiting for the scanner (open the chute to continue)"),
        ])
        #expect(m.handle(.released) == [])
        #expect(m.handle(.scannerArrived) == [.startDevice])
        let effects = m.handle(.scanner(.connected(model: "S", firmwareUploaded: true, usbPower: false)))
        #expect(effects.suffix(2) == [
            .status("ready, 2 pages so far. Load paper and press Scan, or save."),
            .prompt(SessionMachine.savePrompt),
        ])
    }

    @Test func closingTheChuteWhileFeedingIsAFeedErrorThenFinishes() {
        var m = feeding()
        #expect(m.handle(.scanner(.disconnected)) == [
            .warning("the chute closed while reading sheet 2. That sheet is discarded"),
        ])
        #expect(m.handle(.released) == [.end(.finished(name: nil))])
    }

    @Test func closingTheChuteWhileFeedingFinishesEvenWithoutFinishOnClose() {
        var m = waiting(finishOnClose: false)
        _ = m.handle(.batchStarted)
        _ = m.handle(.sheetStarted(number: 1, pages: 0))
        _ = m.handle(.scanner(.disconnected))
        #expect(m.handle(.released) == [.end(.finished(name: nil))])
    }

    @Test func aScannerArrivingWhileFinishingIsIgnored() {
        var m = waiting(pages: 2)
        _ = m.handle(.endOfInput)
        _ = m.handle(.released)
        #expect(m.handle(.scannerArrived) == [])
    }

    // Errors.

    @Test func feedErrorKeepsTheSessionGoing() {
        var m = feeding()
        #expect(m.handle(.feedError(sheet: 2, message: "timeout")) == [
            .warning("feed error on sheet 2: timeout. That sheet is discarded; reload the stack from sheet 2 and press Scan"),
        ])
        #expect(m.handle(.batchFinished(sheets: 1, pages: 2)) == [
            .status("2 pages so far."), .prompt(SessionMachine.savePrompt),
        ])
        #expect(m.pending == nil)
    }

    @Test func feedErrorWithOnceFails() {
        var m = feeding(once: true)
        #expect(m.handle(.feedError(sheet: 2, message: "timeout")) == [])
        #expect(m.handle(.batchFinished(sheets: 1, pages: 2)) == [.stopDevice])
        #expect(m.handle(.released) == [.end(.failed("feed error on sheet 2: timeout"))])
    }

    @Test func aRawPageNotWrittenStopsTheFeedAndFails() {
        var m = feeding()
        #expect(m.handle(.rawPageNotWritten("sheet-002-front.ppm: disk full")) == [.stopFeed])
        #expect(m.handle(.batchFinished(sheets: 2, pages: 4)) == [.stopDevice])
        #expect(m.handle(.released) == [
            .end(.failed("a raw page could not be written (sheet-002-front.ppm: disk full), nothing saved")),
        ])
    }

    @Test func deviceFailureEndsTheSession() {
        var m = waiting(pages: 2)
        #expect(m.handle(.scanner(.failed(.firmware("rejected")))) == [])
        #expect(m.handle(.released) == [.end(.failed("rejected"))])
    }

    @Test func failureOutranksCancel() {
        var m = waiting(pages: 2)
        _ = m.handle(.interrupt)
        _ = m.handle(.scanner(.failed(.firmware("rejected"))))
        #expect(m.handle(.released) == [.end(.failed("rejected"))])
    }
}
