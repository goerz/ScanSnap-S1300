// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

@Suite struct SessionFolders {
    @Test func writesPagesAndRecord() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: [])
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let folder = try SessionFolder.create(root: root, date: date, settingsTOML: settings.renderTOML())
        let second = try SessionFolder.create(root: root, date: date, settingsTOML: "")
        #expect(second.url.lastPathComponent == folder.url.lastPathComponent + "-2")

        let page = PageBuffer(width: 4, capacity: 10)
        page.height = 3
        page.row(1)[0] = 200
        let sheet = ScannedSheet(number: 1, pages: [(side: .front, page: page)], linesRead: 21, linesReported: 3, blocks: 1, seconds: 0.5)
        folder.describe(["model": .string("ScanSnap S1300"), "resolution": .integer(300)])
        let files = folder.add(sheet, batch: 1, resolution: 300)
        #expect(folder.waitUntilWritten().isEmpty)
        #expect(files.map(\.lastPathComponent) == ["sheet-001-front.ppm"])

        let ppm = try Data(contentsOf: files[0])
        let header = Data("P6\n4 3\n255\n".utf8)
        #expect(ppm.prefix(header.count) == header)
        #expect(ppm.count == header.count + 4 * 3 * 3)
        #expect(ppm[header.count + 12] == 200)

        let text = try String(contentsOf: folder.url.appending(path: "session.toml"), encoding: .utf8)
        let table = try TOMLReader.parse(text)
        guard case let .table(session)? = table["session"], case let .array(pages)? = session["page"],
              case let .table(first)? = pages.first else {
            Issue.record("no [[session.page]] in\n\(text)")
            return
        }
        #expect(first["file"] == .string("sheet-001-front.ppm"))
        #expect(first["height"] == .integer(3))
        #expect(session["model"] == .string("ScanSnap S1300"))
        // Without [session], the record loads as a profile.
        var settingsOnly = table
        settingsOnly["session"] = nil
        _ = try Schema.validate(table: settingsOnly, origin: "session.toml")
    }

    @Test func batchRecordsTheAcquisitionState() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try SessionFolder.create(root: root, settingsTOML: "")
        folder.recordBatch(1, calibration: nil, targets: CalibrationTargets(), resolution: 300, usbPower: false)
        _ = folder.waitUntilWritten()
        let table = try TOMLReader.parse(String(contentsOf: folder.url.appending(path: "session.toml"), encoding: .utf8))
        guard case let .table(session)? = table["session"], case let .array(batches)? = session["batch"],
              case let .table(batch)? = batches.first else {
            Issue.record("no [[session.batch]]")
            return
        }
        #expect(batch["calibration_version"] == .integer(Int64(Acquisition.calibrationVersion)))
        #expect(batch["white_target"] == .array(CalibrationTargets().white.map { .float($0) }))
        #expect(batch["channel_balance"] == .array(CalibrationTargets().channelBalance.map { .float($0) }))
        #expect(batch["resolution"] == .integer(300))
        #expect(batch["power"] == .string("ac"))
        #expect(batch["firmware_md5"] == .string(Firmware.md5))
    }

    @Test func readsAFolderBack() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try SessionFolder.create(root: root, settingsTOML: "")
        for number in 1...2 {
            let front = PageBuffer(width: 5, capacity: 4)
            front.height = 4
            let back = PageBuffer(width: 5, capacity: 4)
            back.height = 3
            folder.add(ScannedSheet(number: number, pages: [(side: .front, page: front), (side: .back, page: back)],
                                    linesRead: 4, linesReported: 4, blocks: 1, seconds: 0), batch: 1, resolution: 150)
        }
        #expect(folder.waitUntilWritten().isEmpty)
        let record = try SessionRecord.read(folder.url)
        #expect(record.pages.map(\.file.lastPathComponent) == [
            "sheet-001-front.ppm", "sheet-001-back.ppm", "sheet-002-front.ppm", "sheet-002-back.ppm",
        ])
        #expect(record.pages[1].side == .back && record.pages[1].height == 3 && record.pages[1].resolution == 150)

        // A truncated page is refused.
        let handle = try FileHandle(forWritingTo: record.pages[3].file)
        try handle.truncate(atOffset: 20)
        try handle.close()
        #expect(throws: SessionRecord.ReadError.self) { try SessionRecord.read(folder.url) }
        #expect(throws: SessionRecord.ReadError.self) { try SessionRecord.read(root) }
    }

    @Test func folderNamesGiveTheirDate() {
        #expect(SessionFolder.creationDate(ofFolderNamed: "2026-12-03-120803") != nil)
        #expect(SessionFolder.creationDate(ofFolderNamed: "2026-12-03-120803-2") != nil)
        #expect(SessionFolder.creationDate(ofFolderNamed: "notes") == nil)
        #expect(SessionFolder.creationDate(ofFolderNamed: "2026-12-03") == nil)
        #expect(SessionFolder.creationDate(ofFolderNamed: "2026-12-03-12080x") == nil)
    }

    @Test func savesAreAppendedToTheRecord() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try SessionFolder.create(root: root, settingsTOML: "")
        folder.unlock()
        // Two runs that opened the record before either wrote to it.
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            SessionRecord.appendSaved([URL(filePath: "/out/doc-\(i).pdf")], to: folder.url)
        }
        let table = try TOMLReader.parse(String(contentsOf: folder.url.appending(path: "session.toml"), encoding: .utf8))
        guard case let .array(saved)? = table["saved"] else {
            Issue.record("no [[saved]] tables")
            return
        }
        let files = saved.compactMap { if case let .table(t) = $0, case let .string(f)? = t["file"] { f } else { nil } }
        #expect(Set(files) == Set((0..<8).map { "/out/doc-\($0).pdf" }))
        #expect(try SessionRecord.read(folder.url).pages.isEmpty)
    }

    @Test func aHeldFolderIsNotRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let old = try SessionFolder.create(root: root, date: now - 40 * 86400, settingsTOML: "")
        old.unlock()
        var hold = SessionFolder.Hold(old.url)
        #expect(hold != nil)
        #expect(SessionFolder.Hold(old.url) == nil, "one hold at a time")
        #expect(SessionFolder.removeExpired(root: root, olderThan: TimeSpan(parsing: "30d")!, now: now).isEmpty)
        hold = nil
        #expect(SessionFolder.removeExpired(root: root, olderThan: TimeSpan(parsing: "30d")!, now: now).count == 1)
    }

    @Test func aPageThatCannotBeWrittenIsNotRecorded() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try SessionFolder.create(root: root, settingsTOML: "")
        // A folder in the way of one page makes its write fail.
        let blocked = folder.url.appending(path: "sheet-002-front.ppm")
        try FileManager.default.createDirectory(at: blocked.appending(path: "x"), withIntermediateDirectories: true)
        for number in 1...2 {
            let front = PageBuffer(width: 5, capacity: 4)
            front.height = 4
            let back = PageBuffer(width: 5, capacity: 4)
            back.height = 3
            folder.add(ScannedSheet(number: number, pages: [(side: .front, page: front), (side: .back, page: back)],
                                    linesRead: 4, linesReported: 4, blocks: 1, seconds: 0), batch: 1, resolution: 150)
        }
        let errors = folder.waitUntilWritten()
        #expect(errors.count == 1 && errors[0].hasPrefix("sheet-002-front.ppm: "))
        let record = try SessionRecord.read(folder.url)
        #expect(record.pages.map(\.file.lastPathComponent) == ["sheet-001-front.ppm", "sheet-001-back.ppm", "sheet-002-back.ppm"])
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted()
        #expect(left == ["session.toml", "sheet-001-back.ppm", "sheet-001-front.ppm", "sheet-002-back.ppm", "sheet-002-front.ppm"],
                "no temporary file is left")
        folder.unlock()
    }

    @Test func expiredFoldersAreRemovedButNotHeldOrForeignOnes() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let day: TimeInterval = 86400
        let old = try SessionFolder.create(root: root, date: now - 40 * day, settingsTOML: "")
        old.unlock()
        let held = try SessionFolder.create(root: root, date: now - 41 * day, settingsTOML: "")
        let kept = try SessionFolder.create(root: root, date: now - 42 * day, settingsTOML: "")
        kept.unlock()
        let recent = try SessionFolder.create(root: root, date: now - 2 * day, settingsTOML: "")
        recent.unlock()
        let foreign = root.appending(path: "notes")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)

        let removed = SessionFolder.removeExpired(root: root, olderThan: TimeSpan(parsing: "30d")!, now: now, keeping: kept.url)
        #expect(removed.map(\.lastPathComponent) == [old.url.lastPathComponent])
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(left == Set([held.url.lastPathComponent, kept.url.lastPathComponent, recent.url.lastPathComponent, "notes"]))
        held.unlock()
        let heldPath = held.url.path
        let inUse = SessionFolder.isInUse(held.url)
        let removedAfter = SessionFolder.removeExpired(root: root, olderThan: TimeSpan(parsing: "30d")!, now: now, keeping: kept.url)
        if removedAfter.count != 1 {
            // A flake seen about once in five full runs: say who holds the
            // folder, whether it stays held, and what is in it.
            let lsof = Process()
            lsof.executableURL = URL(filePath: "/usr/sbin/lsof")
            lsof.arguments = ["-n", "-P", "+c", "0", heldPath]
            let pipe = Pipe()
            lsof.standardOutput = pipe
            try? lsof.run()
            lsof.waitUntilExit()
            let holders = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let stillHeld = SessionFolder.isInUse(held.url)
            Thread.sleep(forTimeInterval: 0.5)
            let heldLater = SessionFolder.isInUse(held.url)
            var why = "in use: \(inUse), right after: \(stillHeld), 0.5 s later: \(heldLater); pid \(getpid()); "
                + "left: \((try? FileManager.default.contentsOfDirectory(atPath: heldPath)) ?? []); lsof: \(holders)"
            do { try FileManager.default.removeItem(atPath: heldPath) } catch { why += "; remove: \(error)" }
            Issue.record("the released folder was not removed: \(why)")
        }
    }
}
