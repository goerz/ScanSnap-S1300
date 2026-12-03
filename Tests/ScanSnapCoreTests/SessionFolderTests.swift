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
}
