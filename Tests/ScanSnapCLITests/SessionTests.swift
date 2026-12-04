// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapMac
import ScanSnapTestSupport

/// A scanner on a simulated bus: it arrives when the session starts watching,
/// and the test drives the session through `send` and the simulator.
final class SimulatedBus: @unchecked Sendable {
    let transport: any USBTransport
    let released = Atomic<Int>(0)

    init(_ transport: any USBTransport) {
        self.transport = transport
    }

    var environment: DeviceEnvironment {
        DeviceEnvironment(
            isPresent: { true },
            watch: {
                AsyncStream { continuation in
                    continuation.yield(.arrived(self.connection))
                }
            },
            firmware: { () throws(DeviceError) -> Firmware in Firmware(uncheckedPayload: []) }
        )
    }

    var connection: ScannerConnection {
        ScannerConnection(open: { _ in self.transport }, release: { self.released.add(1, ordering: .sequentiallyConsistent) })
    }
}

/// Runs a session against `bus` while `drive` acts on it, and returns how it
/// ended, what it printed, and the folder root.
private func runSession(
    _ bus: SimulatedBus, once: Bool = false, arguments: [String] = [], environment: DeviceEnvironment? = nil,
    drive: @escaping @Sendable (Session, Capture) async throws -> Void
) async throws -> (outcome: SessionMachine.Outcome, output: String, session: Session, root: URL, log: Capture) {
    let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-session-\(UUID().uuidString)")
    let resolved = try settings(["--simplex"] + arguments)
    let capture = Capture()
    let console = Console(level: .verbose, sink: capture, isTerminal: false)
    var options = Session.Options()
    options.once = once
    options.attachTerminal = false
    options.interactive = true
    options.folderRoot = root
    options.environment = [:]
    options.proposal = { pages, _ in "doc-\(pages).pdf" }
    let session = Session(settings: resolved.settings, console: console, options: options,
                          settingsTOML: resolved.renderTOML(), devices: environment ?? bus.environment)
    let driver = Task {
        do {
            try await drive(session, capture)
        } catch {
            // End the session rather than hang the test.
            session.send(.interrupt)
            session.send(.interrupt)
        }
    }
    let outcome = try await session.run()
    driver.cancel()
    _ = session.closeFolder()
    return (outcome, capture.text, session, root, capture)
}

/// Saves into `directory` with the default settings.
private func finisher(_ directory: URL, encoder: any ImageEncoder = ImageIOEncoder()) -> Finisher {
    let settings = try! ResolvedSettings.resolve(
        profile: Profile(name: "default", path: nil, values: [:]),
        overrides: [Override(path: "output.directory", value: .string(directory.path), option: "-d")]
    ).settings
    return Finisher(settings: settings, output: nil, formatIsFixed: false, workingDirectory: directory, encoder: encoder)
}

/// ImageIO that runs `hook` once, when the first image file is begun.
private final class HookedEncoder: ImageEncoder, @unchecked Sendable {
    private let base = ImageIOEncoder()
    private let lock = NSLock()
    private var hook: (@Sendable () -> Void)?

    init(_ hook: @escaping @Sendable () -> Void) {
        self.hook = hook
    }

    private func once() {
        lock.withLock {
            defer { hook = nil }
            return hook
        }?()
    }

    func jpeg(_ page: RasterPage, quality: Int) throws(EncodeError) -> Data {
        once()
        return try base.jpeg(page, quality: quality)
    }

    func write(_ pages: [RasterPage], to url: URL, format: Settings.Format, options: ImageFileOptions) throws(EncodeError) {
        once()
        try base.write(pages, to: url, format: format, options: options)
    }

    func write(pageCount: Int, to url: URL, format: Settings.Format, options: ImageFileOptions,
               page: (Int) throws(EncodeError) -> RasterPage) throws(EncodeError) {
        once()
        try base.write(pageCount: pageCount, to: url, format: format, options: options, page: page)
    }
}

/// Waits until the session has printed `text`.
private func until(_ capture: Capture, prints text: String, count: Int = 1, seconds: Double = 20) async throws {
    let end = Date().addingTimeInterval(seconds)
    while capture.snapshot.components(separatedBy: text).count - 1 < count {
        guard Date() < end else {
            Issue.record("timed out waiting for \"\(text)\"; output so far:\n\(capture.snapshot)")
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}

private func simulator(sheets: Int, lines: Int = 40) throws -> SimulatedScanner {
    let mode = try #require(ScanMode.select(resolution: 300, usbPower: false))
    return SimulatedScanner(mode: mode, sheets: sheets, sheetLines: lines)
}

@Suite(.serialized) struct SessionRuns {
    @Test func buttonScansAndEnterFinishes() async throws {
        let sim = try simulator(sheets: 2)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "chute empty, 2 pages so far")
            session.send(.line(""))
        }
        #expect(result.outcome == .finished(name: nil))
        #expect(result.session.pageFiles.map(\.lastPathComponent) == ["sheet-001-front.ppm", "sheet-002-front.ppm"])
        #expect(result.output.contains("scansnap: scanning, sheet 2 (1 pages)"))
        // The status poll's trace can come between the two lines.
        let messages = result.output.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("scansnap: usb ") }.joined(separator: "\n")
        #expect(messages.contains("scansnap: proposed name: doc-2.pdf\n" + SessionMachine.savePrompt))
        #expect(bus.released.load(ordering: .sequentiallyConsistent) == 1)
        // The lamp went off after the stack.
        #expect(sim.commands.contains(0xd0))
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func interruptDuringTheFeedStopsAfterTheSheetAndKeepsWaiting() async throws {
        let sim = try simulator(sheets: 4, lines: 400)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "scanning, sheet 1")
            session.send(.interrupt)
            try await until(out, prints: "feed stopped, 1 pages so far")
            // Back to waiting: the button scans the rest.
            sim.pressButton()
            // Three long sheets: allow for a loaded machine.
            try await until(out, prints: "chute empty, 4 pages so far", seconds: 90)
            session.send(.endOfInput)
        }
        #expect(result.outcome == .finished(name: nil))
        #expect(result.session.pageFiles.count == 4)
        #expect(sim.sheetsInChute == 0)
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func interruptWhileWaitingCancelsAndKeepsThePages() async throws {
        let sim = try simulator(sheets: 1)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "chute empty, 1 pages so far")
            session.send(.interrupt)
        }
        #expect(result.outcome == .cancelled)
        let folder = try #require(result.session.folder)
        #expect(FileManager.default.fileExists(atPath: folder.url.appending(path: "sheet-001-front.ppm").path))
        do {
            try await ScanSnapCommand.conclude(session: result.session, outcome: result.outcome, finisher: finisher(result.root),
                                         console: Console(level: .quiet, sink: Capture()), stdout: Capture())
            Issue.record("a cancelled session must not exit 0")
        } catch let error as ExitError {
            #expect(error.status == .cancelled)
            #expect(error.message.contains("scansnap --reprocess \(folder.url.path)"))
        }
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func closingTheChuteMidSheetDiscardsThatSheetAndFinishes() async throws {
        let sim = try simulator(sheets: 3, lines: 200)
        sim.fail(atBlock: 3, .unplug)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { _, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
        }
        #expect(result.outcome == .finished(name: nil))
        #expect(result.session.pageFiles.isEmpty)
        #expect(result.output.contains("warning: the chute closed while reading sheet 1. That sheet is discarded"))
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func aJamIsReportedAndTheSessionGoesOn() async throws {
        let sim = try simulator(sheets: 2, lines: 200)
        sim.fail(atBlock: 2, .jam)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "reload the stack from sheet 1 and press Scan")
            try await until(out, prints: "0 pages so far.")
            // The jammed sheet is reloaded with the rest.
            sim.load(sheets: 1)
            sim.pressButton()
            try await until(out, prints: "chute empty, 2 pages so far")
            session.send(.line("statement"))
        }
        #expect(result.outcome == .finished(name: "statement"))
        #expect(result.session.pageFiles.map(\.lastPathComponent) == ["sheet-001-front.ppm", "sheet-002-front.ppm"])
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func aBlockThatComesLateIsReadAwayBeforeTheLampGoesOff() async throws {
        let sim = try simulator(sheets: 2, lines: 200)
        sim.fail(atBlock: 2, .late)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "reload the stack from sheet 1 and press Scan")
            try await until(out, prints: "0 pages so far.")
            sim.load(sheets: 1)
            sim.pressButton()
            try await until(out, prints: "chute empty, 2 pages so far")
            session.send(.line("statement"))
        }
        // Before, lamp off took the first late byte for its ACK, left the
        // command half done, and the session failed.
        #expect(result.outcome == .finished(name: "statement"))
        #expect(result.session.pageFiles.map(\.lastPathComponent) == ["sheet-001-front.ppm", "sheet-002-front.ppm"])
        // After the late block: lamp off, then the status poll.
        let commands = sim.commands
        let failed = try #require(commands.firstIndex(of: 0xd3).flatMap { first in
            commands[(first + 1)...].firstIndex(of: 0xd3)
        })
        #expect(Array(commands[(failed + 1)...].prefix(2)) == [0xd0, 0x33])
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func aScannerThatStopsAnsweringEndsTheSessionWithShortWaits() async throws {
        let sim = try simulator(sheets: 1, lines: 200)
        sim.fail(atBlock: 2, .dead)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { _, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
        }
        guard case let .failed(reason) = result.outcome else {
            Issue.record("expected a failure, got \(result.outcome)")
            return
        }
        #expect(reason.hasPrefix("the scanner stopped answering"))
        // The block read and its retry wait the data timeout; the drain
        // waits once for quiet; lamp off and the poll each wait briefly,
        // once, with no second try.
        let waits = sim.waitsSinceFault
        #expect(waits.prefix(2) == [Scanner.defaultTimeout, Scanner.defaultTimeout])
        #expect(waits.dropFirst(2).first == Acquisition.drainQuiet)
        #expect(waits.dropFirst(3).allSatisfy { $0 == Acquisition.closingTimeout })
        #expect(waits.dropFirst(3).count == 2, "lamp off and the poll fail at their first write")
        #expect(waits.reduce(0, +) <= Acquisition.longestStop())
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func closingTheChuteWithoutFinishOnCloseKeepsWaiting() async throws {
        let sim = try simulator(sheets: 1)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus, arguments: ["-s", "scan.finish_on_close=false"]) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "chute empty, 1 pages so far")
            sim.unplug()
            try await until(out, prints: "waiting for the scanner (open the chute to continue)")
            try await Task.sleep(for: .milliseconds(200))
            session.send(.terminate)
        }
        #expect(result.outcome == .finished(name: nil))
        #expect(result.session.pageFiles.count == 1)
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func onceWithAnEmptyChuteSavesNothing() async throws {
        let sim = try simulator(sheets: 0)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus, once: true) { _, _ in }
        #expect(result.outcome == .finished(name: nil))
        #expect(result.session.folder == nil)
        await #expect(throws: ExitError.self) {
            try await ScanSnapCommand.conclude(session: result.session, outcome: result.outcome, finisher: finisher(result.root),
                                               console: Console(level: .quiet, sink: Capture()), stdout: Capture())
        }
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func onceScansTheStackAndPrintsThePages() async throws {
        let sim = try simulator(sheets: 2)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus, once: true) { _, _ in }
        #expect(result.outcome == .finished(name: nil))
        let stdout = Capture()
        try await ScanSnapCommand.conclude(session: result.session, outcome: result.outcome, finisher: finisher(result.root),
                                     console: Console(level: .quiet, sink: Capture()), stdout: stdout)
        let saved = stdout.snapshot.split(separator: "\n").map(String.init)
        #expect(saved.count == 1 && saved[0].hasSuffix(".pdf"))
        let pdf = String(decoding: try Data(contentsOf: URL(filePath: saved[0])), as: UTF8.self)
        #expect(pdf.contains("/Count 2"))
        try? FileManager.default.removeItem(at: result.root)
    }
}

@Suite(.serialized) struct SavingAtTheEnd {
    /// A name in a missing directory fails the save; the session asks again,
    /// and a name with another extension saves in that format.
    @Test func theFolderRecordsTheVersionAndLogsTheSession() async throws {
        let sim = try simulator(sheets: 1)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "chute empty")
            session.send(.line(""))
        }
        defer { try? FileManager.default.removeItem(at: result.root) }
        let folder = try #require(result.session.folder)
        let record = try String(contentsOf: folder.url.appending(path: "session.toml"), encoding: .utf8)
        #expect(record.contains("\nscansnap = \"\(ScanSnapCommand.version)\"\n"))
        let log = try String(contentsOf: folder.url.appending(path: SessionLog.fileName), encoding: .utf8)
        let lines = log.split(separator: "\n").map { String($0.dropFirst(24)) }
        #expect(lines.first?.hasPrefix("session by scansnap \(ScanSnapCommand.version): scansnap") == true)
        #expect(lines.contains("scansnap: ready. Load paper and press Scan. Enter saves, Ctrl+C cancels."))
        #expect(lines.contains { $0.hasPrefix("prompt: ") })
    }

    @Test func aFailedSaveAsksAgain() async throws {
        let sim = try simulator(sheets: 1)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "chute empty, 1 pages so far")
            session.send(.line("no-such-dir/letter"))
        }
        #expect(result.outcome == .finished(name: "no-such-dir/letter"))
        let out = Capture()
        let session = result.session
        // The prompt is the session's; the save's messages go to `out`. The
        // answer is typed once the prompt asking again is shown: anything
        // typed before is discarded.
        let shown = result.log.snapshot.components(separatedBy: SessionMachine.savePrompt).count - 1
        let answer = Task {
            try await until(result.log, prints: SessionMachine.savePrompt, count: shown + 1)
            session.send(.line("letter.png"))
        }
        let stdout = Capture()
        try await ScanSnapCommand.conclude(session: session, outcome: result.outcome, finisher: finisher(result.root),
                                           console: Console(level: .normal, sink: out, isTerminal: false), stdout: stdout)
        try await answer.value
        #expect(out.snapshot.contains("warning: the directory \(result.root.appending(path: "no-such-dir").path) does not exist"))
        #expect(stdout.snapshot == result.root.appending(path: "letter.png").path + "\n")
        try? FileManager.default.removeItem(at: result.root)
    }

    /// Ctrl+C while the pages are saved cancels the save: no file under a
    /// final or a temporary name, the session folder kept, exit 130 with
    /// the --reprocess command. SIGTERM and SIGHUP let the save end.
    @Test(arguments: [SessionMachine.Input.interrupt, .terminate])
    func aSignalDuringTheSave(_ signal: SessionMachine.Input) async throws {
        let sim = try simulator(sheets: 2)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "chute empty")
            session.send(.line("letter.png"))
        }
        defer { try? FileManager.default.removeItem(at: result.root) }
        let session = result.session
        let encoder = HookedEncoder { session.send(signal) }
        let out = Capture()
        let stdout = Capture()
        do {
            try await ScanSnapCommand.conclude(session: session, outcome: result.outcome, finisher: finisher(result.root, encoder: encoder),
                                               console: Console(level: .normal, sink: out, isTerminal: false), stdout: stdout)
            #expect(signal == .terminate, "the save ran to its end")
        } catch let error as ExitError {
            #expect(signal == .interrupt)
            let folder = try #require(session.folder)
            #expect(error.status == .cancelled)
            #expect(error.message == "cancelled, nothing saved. The raw pages are in \(folder.url.path); "
                + "to save them: scansnap --reprocess \(ScanSnapCommand.shellQuoted(folder.url.path))")
            #expect(FileManager.default.fileExists(atPath: folder.url.path))
            #expect(stdout.snapshot.isEmpty)
        }
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: result.root.path)) ?? []).filter { $0.contains("letter") }
        if signal == .interrupt {
            #expect(left.isEmpty)
        } else {
            #expect(!left.isEmpty && !left.contains { $0.hasPrefix(".") })
        }
    }

    @Test func aRawPageThatCannotBeWrittenStopsTheScan() async throws {
        // Pages are written in the background, and the simulator feeds
        // without pause: a short stack can run out on a busy machine before
        // the failed write is known.
        let sim = try simulator(sheets: 40)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            let folder = try #require(session.folder)
            try FileManager.default.createDirectory(at: folder.url.appending(path: "sheet-001-front.ppm/x"),
                                                    withIntermediateDirectories: true)
            sim.pressButton()
        }
        guard case let .failed(reason) = result.outcome else {
            Issue.record("expected a failure, got \(result.outcome)")
            return
        }
        #expect(reason.hasPrefix("a raw page could not be written (sheet-001-front.ppm: "))
        #expect(sim.sheetsInChute > 0, "the stack stops before its end")
        let folder = try #require(result.session.folder)
        let log = Capture()
        do {
            try await ScanSnapCommand.conclude(session: result.session, outcome: result.outcome, finisher: finisher(result.root),
                                               console: Console(level: .normal, sink: log), stdout: Capture())
            Issue.record("a document without one of its pages must not be saved")
        } catch let error as ExitError {
            #expect(error.status == .error)
        }
        #expect(log.snapshot.contains("could not write sheet-001-front.ppm"))
        #expect(log.snapshot.contains("to save them: scansnap --reprocess \(folder.url.path)"))
        let record = try SessionRecord.read(folder.url)
        #expect(!record.pages.map(\.file.lastPathComponent).contains("sheet-001-front.ppm"))
        let saved = try FileManager.default.contentsOfDirectory(atPath: result.root.path).filter { $0.hasSuffix(".pdf") }
        #expect(saved.isEmpty)
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func aScannerHeldByAnotherRunFailsWithoutASession() async throws {
        let sim = try simulator(sheets: 1)
        let held = SimulatedBus(sim)
        let message = OpenError.busy(owner: "scansnap").description
        let busy = DeviceEnvironment(
            isPresent: { true },
            watch: {
                AsyncStream { continuation in
                    continuation.yield(.arrived(ScannerConnection(
                        open: { _ throws(DeviceError) -> any USBTransport in throw .transport(.failed(message)) },
                        release: { held.released.add(1, ordering: .sequentiallyConsistent) })))
                }
            },
            firmware: held.environment.firmware
        )
        let result = try await runSession(SimulatedBus(sim), environment: busy) { _, _ in }
        guard case let .failed(reason) = result.outcome else {
            Issue.record("expected a failure, got \(result.outcome)")
            return
        }
        #expect(reason.contains("the scanner is in use by another program (scansnap). Quit it and try again"))
        #expect(held.released.load(ordering: .sequentiallyConsistent) == 1)
        #expect(result.session.pageFiles.isEmpty)
        do {
            try await ScanSnapCommand.conclude(session: result.session, outcome: result.outcome, finisher: finisher(result.root),
                                               console: Console(level: .quiet, sink: Capture()), stdout: Capture())
            Issue.record("a held scanner must not exit 0")
        } catch let error as ExitError {
            #expect(error.status == .error)
        }
        #expect(sim.sheetsInChute == 1, "the other run's paper is not touched")
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func afterCtrlDAFailedSaveDoesNotAskAgain() async throws {
        let sim = try simulator(sheets: 1)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "chute empty, 1 pages so far")
            session.send(.endOfInput)
        }
        #expect(result.session.canAsk)
        let prompts = result.log.snapshot.components(separatedBy: SessionMachine.savePrompt).count
        let log = Capture()
        // Before, the prompt waited for input that could never come.
        do {
            try await ScanSnapCommand.conclude(session: result.session, outcome: result.outcome,
                                               finisher: finisher(result.root.appending(path: "gone")),
                                               console: Console(level: .normal, sink: log, isTerminal: false), stdout: Capture())
            Issue.record("the save cannot succeed")
        } catch let error as ExitError {
            #expect(error.status == .error)
            #expect(error.message.contains("scansnap --reprocess"))
        }
        #expect(result.log.snapshot.components(separatedBy: SessionMachine.savePrompt).count == prompts,
                "no second prompt")
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func inputBeforeTheSavePromptIsDiscarded() async throws {
        let sim = try simulator(sheets: 1)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus) { session, out in
            try await until(out, prints: "ready. Load paper")
            sim.pressButton()
            try await until(out, prints: "chute empty, 1 pages so far")
            session.send(.line("doc"))
        }
        // Typed while the save was running, before any prompt.
        result.session.send(.line("typed-early"))
        result.session.send(.interrupt)
        let log = Capture()
        let gone = result.root.appending(path: "gone")
        // The session's console shows the prompt during the session, and
        // once more when the save fails.
        let shown = result.log.snapshot.components(separatedBy: SessionMachine.savePrompt).count - 1
        let answer = Task {
            try await until(result.log, prints: SessionMachine.savePrompt, count: shown + 1)
            try FileManager.default.createDirectory(at: gone, withIntermediateDirectories: true)
            result.session.send(.line(""))
        }
        try await ScanSnapCommand.conclude(session: result.session, outcome: result.outcome, finisher: finisher(gone),
                                           console: Console(level: .normal, sink: log, isTerminal: false), stdout: Capture())
        try await answer.value
        // Neither the early line nor the early Ctrl+C answered the prompt:
        // Enter retried the proposed name.
        #expect(FileManager.default.fileExists(atPath: gone.appending(path: "doc.pdf").path))
        #expect(!FileManager.default.fileExists(atPath: gone.appending(path: "typed-early.pdf").path))
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func aScannerArrivingWhileTheLastOneIsLeavingIsStartedAfterIt() async throws {
        let first = try simulator(sheets: 0)
        let second = try simulator(sheets: 1)
        let (notices, bus) = AsyncStream.makeStream(of: DeviceEnvironment.Notice.self, bufferingPolicy: .unbounded)
        let firstBus = SimulatedBus(first), secondBus = SimulatedBus(second)
        let environment = DeviceEnvironment(isPresent: { true }, watch: { notices },
                                            firmware: { () throws(DeviceError) -> Firmware in Firmware(uncheckedPayload: []) })
        bus.yield(.arrived(firstBus.connection))
        let result = try await runSession(SimulatedBus(first), arguments: ["-s", "scan.finish_on_close=false"],
                                          environment: environment) { session, out in
            try await until(out, prints: "ready. Load paper")
            // The chute is cycled: the new scanner shows up before the
            // device thread of the old one has noticed that it is gone.
            bus.yield(.arrived(secondBus.connection))
            try await Task.sleep(for: .milliseconds(100))
            first.unplug()
            // Before, the session waited here for good.
            try await until(out, prints: "ready. Load paper", count: 2)
            second.pressButton()
            try await until(out, prints: "chute empty, 1 pages so far")
            session.send(.endOfInput)
        }
        #expect(!second.commands.isEmpty, "the second scanner was opened")
        #expect(result.outcome == .finished(name: nil))
        #expect(result.session.pageFiles.count == 1)
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func theFolderIsHeldUntilTheSessionIsConcluded() async throws {
        let sim = try simulator(sheets: 1)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus, once: true) { _, _ in }
        let folder = try #require(result.session.folder)
        // runSession has closed the folder, as conclude does first.
        #expect(SessionFolder.isInUse(folder.url))
        result.session.releaseFolder()
        #expect(eventually { !SessionFolder.isInUse(folder.url) })
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func withoutATerminalAFailedSaveKeepsThePages() async throws {
        let sim = try simulator(sheets: 1)
        let bus = SimulatedBus(sim)
        let result = try await runSession(bus, once: true) { _, _ in }
        let missing = finisher(result.root.appending(path: "gone"))
        do {
            try await ScanSnapCommand.conclude(session: result.session, outcome: result.outcome, finisher: missing,
                                               console: Console(level: .quiet, sink: Capture()), stdout: Capture())
            Issue.record("the save cannot succeed")
        } catch let error as ExitError {
            #expect(error.status == .error)
            #expect(error.message.contains("scansnap --reprocess"))
        }
        #expect(result.session.folder != nil)
        try? FileManager.default.removeItem(at: result.root)
    }

    @Test func upRecallsANameThatSavesToTheSameFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "scansnap-recall-\(UUID().uuidString)")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let single = finisher(dir)
        let name = try #require(single.editableProposal(pages: 4, scanDate: date))
        #expect(name.hasSuffix(".pdf") && !name.contains("/"))
        #expect(single.proposal(pages: 4, scanDate: date) == name)
        var settings = single.settings
        settings.output.split = 2
        let split = Finisher(settings: settings, output: nil, formatIsFixed: false, workingDirectory: dir,
                             encoder: ImageIOEncoder())
        let stem = String(name.dropLast(".pdf".count))
        #expect(split.proposal(pages: 4, scanDate: date) == "\(stem)-001.pdf and 1 more")
        #expect(split.editableProposal(pages: 4, scanDate: date) == name)
        // OUTPUT is relative to the working directory, a typed name to
        // output.directory: the recalled name is the full path.
        let output = Finisher(settings: finisher(dir).settings, output: "letter", formatIsFixed: false,
                              workingDirectory: dir, encoder: ImageIOEncoder())
        #expect(output.editableProposal(pages: 1, scanDate: date) == dir.appending(path: "letter.pdf").path)
    }

    @Test func missingDirectoriesAreFoundAtStartup() throws {
        let gone = finisher(URL(filePath: "/nonexistent-scansnap"))
        #expect(throws: ExitError.self) { try gone.checkDestination() }
        let dir = FileManager.default.temporaryDirectory
        let output = Finisher(settings: gone.settings, output: "/nonexistent-scansnap-2/x.pdf", formatIsFixed: false,
                              workingDirectory: dir, encoder: ImageIOEncoder())
        do {
            try output.checkDestination()
        } catch {
            #expect(error.status == .usage)
        }
    }
}

@Suite struct ConsolePrompt {
    @Test func aPromptLeftUnansweredIsErased() {
        let out = Capture()
        let console = Console(level: .normal, sink: out, isTerminal: true)
        console.showPrompt(SessionMachine.savePrompt)
        console.status("chute closed, saving the 2 pages")
        console.dismissPrompt()
        console.status("saved 2 pages")
        #expect(out.snapshot == SessionMachine.savePrompt + "\r\u{1b}[Kscansnap: chute closed, saving the 2 pages\n"
            + SessionMachine.savePrompt + "\r\u{1b}[Kscansnap: saved 2 pages\n")
    }

    @Test func statusLinesKeepThePromptLast() {
        let out = Capture()
        let console = Console(level: .normal, sink: out, isTerminal: true)
        console.showPrompt("Save as: ")
        console.status("paper in the chute")
        #expect(out.snapshot == "Save as: \r\u{1b}[Kscansnap: paper in the chute\nSave as: ")
        console.promptAnswered(endOfInput: true)
        console.status("done")
        #expect(out.snapshot.hasSuffix("Save as: \nscansnap: done\n"))
    }
}

@Suite struct RecordedSessions {
    /// `scansnap --once` with an empty chute, as recorded on the S1300 on
    /// 2026-12-03 (firmware already loaded, AC power): connect, five ingest
    /// attempts answered "no paper", no lamp, and the session ends with no
    /// pages. The status polls between the steps depend on timing, and the
    /// text of the identity reply is reconstructed (the log kept its length).
    @Test func onceWithAnEmptyChute() async throws {
        let ingest: [USBStep] = [.write([0x1b, 0xd4]), .read([0x06]), .write([0x01]), .read([0x15])]
        let script = ScriptedTransport(
            [
                .readError(.timeout),
                .write([0x1b, 0x03]), .read([0x98, 0x42]),
                .write([0x1b, 0x13]), .read(Array("FUJITSU ScanSnap S1300     0M00".utf8) + [0]),
                .write([0x1b, 0x03]), .read([0x18, 0x00]),
                .write([0x1b, 0x33]), .read([0x40, 0x70, 0x00, 0x00]),
            ] + Array(repeating: ingest, count: 5).flatMap { $0 },
            idle: (write: [0x1b, 0x33], reply: [0x40, 0x70, 0x00, 0x00])
        )
        let bus = SimulatedBus(script)
        let result = try await runSession(bus, once: true) { _, _ in }
        #expect(script.failure == nil)
        #expect(script.isComplete)
        #expect(script.closed)
        #expect(result.outcome == .finished(name: nil))
        #expect(result.session.folder == nil)
        #expect(result.output.contains("ScanSnap S1300 connected, firmware loaded"))
    }
}

