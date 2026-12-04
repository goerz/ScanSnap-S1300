// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore

/// Failures around a session's raw pages: whatever goes wrong, the raw pages
/// stay, nothing is saved under the final name, and the exit status is not 0.
@Suite struct FailuresOfReprocessing {
    /// A session folder with two duplex sheets of plain white pages, the
    /// folder root, a configuration directory, and an output directory, all
    /// in one temporary folder.
    private func session() throws -> (folder: URL, root: URL, config: URL, output: URL, base: URL) {
        let base = FileManager.default.temporaryDirectory.appending(path: "scansnap-failures-\(UUID().uuidString)")
        let root = base.appending(path: "sessions")
        let config = base.appending(path: "config")
        let output = base.appending(path: "out")
        for url in [config, output] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let folder = try SessionFolder.create(root: root, settingsTOML: "")
        folder.describe(["resolution": .integer(150)])
        for number in 1...2 {
            let pages: [(side: Side, page: PageBuffer)] = [Side.front, .back].map { side in
                let page = PageBuffer(width: 200, capacity: 150)
                page.height = 150
                for y in 0..<150 { let row = page.row(y); for i in 0..<(200 * 3) { row[i] = 240 } }
                return (side: side, page: page)
            }
            folder.add(ScannedSheet(number: number, pages: pages, linesRead: 150, linesReported: 150, blocks: 1, seconds: 0),
                       batch: 1, resolution: 150)
        }
        #expect(folder.waitUntilWritten().isEmpty)
        folder.unlock()
        return (folder.url, root, config, output, base)
    }

    private func reprocess(_ s: (folder: URL, root: URL, config: URL, output: URL, base: URL),
                           _ more: [String] = [], messages: Capture = Capture()) async -> Int32 {
        await CLI.run(["--reprocess", s.folder.path, "-d", s.output.path, "-n", "doc", "--raw", "--no-ocr", "--quiet"] + more,
                      configDirectory: s.config, sessionRoot: s.root, messages: messages)
    }

    private func contents(_ url: URL) -> [String: Data] {
        // The run's log is appended to whatever happens.
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0 != SessionLog.fileName }
        return Dictionary(uniqueKeysWithValues: names.map { ($0, (try? Data(contentsOf: url.appending(path: $0))) ?? Data()) })
    }

    @Test func eachRunIsLoggedInTheFolderWithItsVersion() async throws {
        let s = try session()
        defer { try? FileManager.default.removeItem(at: s.base) }
        #expect(await reprocess(s) == 0)
        try FileManager.default.removeItem(at: s.output.appending(path: "doc.pdf"))
        // Processed this time, so that processing.toml is written.
        #expect(await CLI.run(["--reprocess", s.folder.path, "-d", s.output.path, "-n", "doc", "--no-ocr", "--quiet"],
                              configDirectory: s.config, sessionRoot: s.root, messages: Capture()) == 0)
        // A page gone: the run fails once the log is open.
        try FileManager.default.removeItem(at: s.folder.appending(path: "sheet-002-back.ppm"))
        #expect(await reprocess(s) == 1)
        let log = try String(contentsOf: s.folder.appending(path: SessionLog.fileName), encoding: .utf8)
        let lines = log.split(separator: "\n").map { String($0.dropFirst(24)) }
        // Every line starts with its time: "2026-12-04 10:15:22.123 ".
        #expect(log.split(separator: "\n").allSatisfy { $0.count > 24 && $0.dropFirst(10).hasPrefix(" ") && $0.dropFirst(23).hasPrefix(" ") })
        let starts = lines.filter { $0.hasPrefix("--reprocess by scansnap \(ScanSnapCommand.version):") }
        #expect(starts.count == 3)
        #expect(lines.filter { $0 == "exit 0" }.count == 2)
        #expect(lines.last == "exit 1")
        #expect(lines.contains { $0.hasPrefix("scansnap: ") && $0.contains("sheet-002-back.ppm") }, "the failure is in the log")
        // Status lines are in the log, though the runs were --quiet.
        #expect(lines.contains { $0.hasPrefix("scansnap: saved ") })
        let processing = try String(contentsOf: s.folder.appending(path: "processing.toml"), encoding: .utf8)
        #expect(processing.contains("\nscansnap = \"\(ScanSnapCommand.version)\"\n"))
    }

    /// A name given with -n wins over the folder's form and its series,
    /// which would otherwise come first.
    @Test func aNameGivenOnTheCommandLineWinsOverTheFolder() async throws {
        let s = try session()
        defer { try? FileManager.default.removeItem(at: s.base) }
        let existing = (1...10).map { String(format: "grid-%03d.pdf", $0) }
        for name in existing { try Data().write(to: s.output.appending(path: name)) }
        #expect(await reprocess(s) == 0)
        let names = try FileManager.default.contentsOfDirectory(atPath: s.output.path)
        #expect(Set(names).subtracting(existing) == ["doc.pdf"])
    }

    @Test func anIntactSessionIsSaved() async throws {
        let s = try session()
        defer { try? FileManager.default.removeItem(at: s.base) }
        #expect(await reprocess(s) == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.output.path) == ["doc.pdf"])
    }

    @Test(arguments: ["missing", "cut short", "too long"])
    func aDamagedRawPageStopsBeforeAnythingIsSaved(damage: String) async throws {
        let s = try session()
        defer { try? FileManager.default.removeItem(at: s.base) }
        let page = s.folder.appending(path: "sheet-002-front.ppm")
        switch damage {
        case "missing": try FileManager.default.removeItem(at: page)
        case "cut short": try Data(try Data(contentsOf: page).prefix(1000)).write(to: page)
        default: try (Data(contentsOf: page) + Data([0])).write(to: page)
        }
        let before = contents(s.folder)
        let refused = Capture()
        #expect(await reprocess(s, messages: refused) == ExitStatus.error.rawValue)
        #expect(refused.text.contains("sheet-002-front.ppm"))
        #expect(refused.text.contains("nothing saved. To save the other pages: scansnap --reprocess \(s.folder.path) --skip-damaged"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.output.path).isEmpty)
        #expect(contents(s.folder) == before, "the session folder is left as it was")

        let skipped = Capture()
        #expect(await reprocess(s, ["--skip-damaged"], messages: skipped) == 0)
        #expect(skipped.text.contains("warning: skipped sheet 2 front: sheet-002-front.ppm "))
        let saved = s.output.appending(path: "doc.pdf")
        #expect(CGPDFDocument(saved as CFURL)?.numberOfPages == 3)
        // The error names the page.
        do {
            _ = try SessionRecord.read(s.folder)
            Issue.record("a damaged session must not read")
        } catch {
            #expect(error.message.hasPrefix(page.path + (damage == "missing" ? " is missing" : " has ")))
        }
    }
}

@Suite struct OptionsOfReprocessing {
    @Test func skipDamagedNeedsReprocess() async throws {
        let config = try emptyStore().configDirectory
        #expect(await CLI.run(["--skip-damaged", "--show-config"], configDirectory: config) == 2)
    }
}

@Suite struct OutputThatCannotBeWritten {
    @Test func aClosedPipeOrTerminalDoesNotStopTheTool() throws {
        signal(SIGPIPE, SIG_IGN)
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        close(ends[0])
        // Before, FileHandle raised an exception here and the process ended.
        DescriptorWriter.write("saved\n", to: ends[1])
        close(ends[1])
        DescriptorWriter.write("saved\n", to: ends[1])
        DescriptorWriter.write("saved\n", to: -1)
    }

    @Test func everyByteReachesAnOpenPipe() throws {
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        defer { close(ends[0]) }
        let text = String(repeating: "ä line\n", count: 1000)
        DescriptorWriter.write(text, to: ends[1])
        close(ends[1])
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(ends[0], &buffer, buffer.count)
            if n <= 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        #expect(String(decoding: data, as: UTF8.self) == text)
    }
}

@Suite struct CancellingTheSave {
    @Test func onlyAnArmedInterruptCancels() {
        let cancel = SaveCancel()
        cancel.interrupt()
        #expect(!cancel.isCancelled, "during the session, Ctrl+C is the session's")
        cancel.arm()
        cancel.interrupt()
        #expect(cancel.check())
        cancel.reset()
        #expect(!cancel.isCancelled, "a save tried again under another name starts afresh")
        cancel.disarm()
        cancel.interrupt()
        #expect(!cancel.isCancelled)
    }

    @Test func aCancelledSaveExits130WithTheWayBack() {
        let folder = URL(filePath: "/tmp/sessions/2026-12-04-101500")
        let plain = ScanSnapCommand.failure(Saver.SaveError(message: "cancelled", kind: .cancelled), folder: folder)
        #expect(plain.status == .cancelled)
        #expect(plain.message == "cancelled, nothing saved. The raw pages are in /tmp/sessions/2026-12-04-101500; "
            + "to save them: scansnap --reprocess /tmp/sessions/2026-12-04-101500")
        let left = ScanSnapCommand.failure(Saver.SaveError(message: "cancelled; could not remove /out/.a.pdf.scansnap-1",
                                                           kind: .cancelled, leftovers: [URL(filePath: "/out/.a.pdf.scansnap-1")]),
                                           folder: folder)
        #expect(left.message.hasPrefix("cancelled, nothing saved (could not remove /out/.a.pdf.scansnap-1). The raw pages"))
        let full = ScanSnapCommand.failure(Saver.SaveError(message: "cannot save /out/a.pdf: No space left on device",
                                                           kind: .destination), folder: folder)
        #expect(full.status == .error)
    }
}

@Suite struct Versions {
    @Test func theCommitOfTheBuildIsInTheVersion() {
        #expect(BuildInfo.version("0.1.0", commit: "abc1234") == "0.1.0 (abc1234)")
        #expect(BuildInfo.version("0.1.0", commit: "abc1234-dirty") == "0.1.0 (abc1234-dirty)")
        #expect(BuildInfo.version("0.1.0", commit: nil) == "0.1.0")
        #expect(BuildInfo.isCommit("abc1234") && BuildInfo.isCommit("abc1234-dirty"))
        for text in ["", "abc", "ABC1234", "abc1234-clean", "abc 1234", "-dirty"] { #expect(!BuildInfo.isCommit(text), "\(text)") }
        // The tests are not built by make: no commit.
        #expect(BuildInfo.commit == nil)
    }
}

@Suite struct Logs {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "scansnap-log-\(UUID().uuidString).txt")
    }

    @Test func everyMessageIsLoggedWhateverTheVerbosity() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let shown = Capture()
        let console = Console(level: .quiet, sink: shown, isTerminal: false)
        console.detail("before the folder")
        console.attachLog(url, header: "session by scansnap 0.1.0")
        console.status("ready")
        console.progress("sheet 1")
        console.warning("odd")
        console.showPrompt("Save as: ")
        console.logEnd(status: 130, message: "cancelled, nothing saved")
        console.status("after the end")
        #expect(shown.snapshot == "scansnap: warning: odd\nSave as: ")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { String($0.dropFirst(24)) }
        #expect(lines == ["session by scansnap 0.1.0", "scansnap: before the folder", "scansnap: ready",
                          "scansnap: warning: odd", "prompt: Save as:", "scansnap: cancelled, nothing saved", "exit 130"])
    }

    @Test func aLogIsAppendedTo() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        for run in 1...2 {
            let console = Console(level: .normal, sink: Capture(), isTerminal: false)
            console.attachLog(url, header: "run \(run)")
            console.logEnd(status: 0, message: nil)
        }
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { String($0.dropFirst(24)) }
        #expect(lines == ["run 1", "exit 0", "run 2", "exit 0"])
    }

    @Test func aLogThatCannotBeOpenedIsLeftOut() {
        let console = Console(level: .normal, sink: Capture(), isTerminal: false)
        console.attachLog(URL(filePath: "/no/such/folder/log.txt"), header: "x")
        console.status("still shown")
        console.logEnd(status: 0, message: nil)
    }
}
