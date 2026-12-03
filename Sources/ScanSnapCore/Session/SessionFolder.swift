// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The folder that joins acquisition and processing: every raw page as the
/// scanner delivered it (unpacked, calibrated, flat-fielded, nothing else),
/// and `session.toml` with the settings and a record per page. Pages are
/// written on a queue of their own, so the device thread never waits for
/// the disk; `session.toml` is replaced atomically after every sheet, so a
/// crash leaves a folder that describes what it holds.
public final class SessionFolder: @unchecked Sendable {
    public let url: URL
    public let created: Date
    private let settingsTOML: String
    private let queue = DispatchQueue(label: "scansnap.session-folder", qos: .utility)
    private let lock = NSLock()
    private var header: [String: TOMLValue] = [:]
    private var batches: [[String: TOMLValue]] = []
    private var records: [[String: TOMLValue]] = []
    private var errors: [String] = []

    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Caches/scansnap/sessions", directoryHint: .isDirectory)
    }

    /// Creates `root/YYYY-MM-DD-HHMMSS/`, with a counter if that exists.
    public static func create(root: URL = defaultRoot, date: Date = Date(), settingsTOML: String) throws -> SessionFolder {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = formatter.string(from: date)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var name = base
        var n = 2
        while true {
            let url = root.appending(path: name, directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                let folder = SessionFolder(url: url, created: date, settingsTOML: settingsTOML)
                try folder.writeRecord()
                return folder
            } catch CocoaError.fileWriteFileExists {
                name = "\(base)-\(n)"
                n += 1
            }
        }
    }

    init(url: URL, created: Date, settingsTOML: String) {
        self.url = url
        self.created = created
        self.settingsTOML = settingsTOML
        header["created"] = .string(ISO8601DateFormatter().string(from: created))
    }

    /// Facts about the scanner and the scan for the `[session]` table.
    public func describe(_ values: [String: TOMLValue]) {
        lock.withLock { header.merge(values) { $1 } }
    }

    /// The file name of a page: `sheet-001-front.ppm`.
    public static func fileName(sheet: Int, side: Side) -> String {
        String(format: "sheet-%03d-%@.ppm", sheet, side.rawValue)
    }

    /// Records a calibration (one per batch).
    public func recordBatch(_ batch: Int, calibration: CalibrationReport?, targets: CalibrationTargets) {
        var t: [String: TOMLValue] = ["batch": .integer(Int64(batch))]
        if let c = calibration {
            t["white_target"] = .array(targets.white.map { .float($0) })
            t["channel_balance"] = .array(targets.channelBalance.map { .float($0) })
            t["analog_offset"] = .array(c.analogOffset.map { .integer(Int64($0)) })
            t["analog_gain"] = .array(c.analogGain.map { .integer(Int64($0)) })
            t["fine_rounds"] = .integer(Int64(c.fineRounds))
            t["fine_converged"] = .bool(c.fineConverged)
            t["white_reference_lines"] = .integer(Int64(c.whiteReferenceLines))
            t["white_front"] = .array(c.whiteRGB[0].map { .float(($0 * 10).rounded() / 10) })
            t["white_back"] = .array(c.whiteRGB[1].map { .float(($0 * 10).rounded() / 10) })
            t["flat_field_clamped"] = .array(c.flatField.clamped.map { .integer(Int64($0)) })
        }
        lock.withLock { batches.append(t) }
        queue.async { self.writeRecordLogged() }
    }

    /// Queues the sheet's pages for writing and records them. Returns the
    /// files, which exist once `waitUntilWritten` returns.
    @discardableResult
    public func add(_ sheet: ScannedSheet, batch: Int, resolution: Int) -> [URL] {
        var urls: [URL] = []
        for (side, page) in sheet.pages {
            let name = Self.fileName(sheet: sheet.number, side: side)
            let file = url.appending(path: name)
            urls.append(file)
            let record: [String: TOMLValue] = [
                "file": .string(name),
                "batch": .integer(Int64(batch)),
                "sheet": .integer(Int64(sheet.number)),
                "side": .string(side.rawValue),
                "width": .integer(Int64(page.width)),
                "height": .integer(Int64(page.height)),
                "resolution": .integer(Int64(resolution)),
                "lines_read": .integer(Int64(sheet.linesRead)),
                "lines_reported": .integer(Int64(sheet.linesReported)),
            ]
            lock.withLock { records.append(record) }
            queue.async {
                do {
                    try Self.writePPM(page, to: file)
                } catch {
                    self.lock.withLock { self.errors.append("\(name): \(error.localizedDescription)") }
                }
            }
        }
        queue.async { self.writeRecordLogged() }
        return urls
    }

    /// Blocks until every queued write is done; returns the errors, if any.
    public func waitUntilWritten() -> [String] {
        queue.sync {}
        return lock.withLock { errors }
    }

    private func writeRecordLogged() {
        do {
            try writeRecord()
        } catch {
            lock.withLock { errors.append("session.toml: \(error.localizedDescription)") }
        }
    }

    func writeRecord() throws {
        try Data(renderRecord().utf8).write(to: url.appending(path: "session.toml"), options: .atomic)
    }

    /// The settings as `--show-config` prints them (so the file loads as a
    /// profile once `[session]` is removed), then `[session]` with
    /// `[[session.batch]]` and `[[session.page]]`.
    func renderRecord() -> String {
        let (header, batches, records) = lock.withLock { (self.header, self.batches, self.records) }
        var lines = [settingsTOML.trimmingCharacters(in: .newlines), "", "[session]"]
        func table(_ t: [String: TOMLValue], order: [String]) {
            let keys = order.filter { t[$0] != nil } + t.keys.filter { !order.contains($0) }.sorted()
            for k in keys { lines.append("\(TOMLValue.key(k)) = \(t[k]!.tomlLiteral)") }
        }
        table(header, order: ["created", "model", "power", "resolution", "native_resolution", "front_lead_in_lines"])
        for b in batches {
            lines += ["", "[[session.batch]]"]
            table(b, order: ["batch"])
        }
        for r in records {
            lines += ["", "[[session.page]]"]
            table(r, order: ["file", "batch", "sheet", "side", "width", "height", "resolution"])
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Binary PPM (P6), 8 bits per channel.
    static func writePPM(_ page: PageBuffer, to url: URL) throws {
        var data = Data("P6\n\(page.width) \(page.height)\n255\n".utf8)
        page.withPixels { data.append($0) }
        try data.write(to: url)
    }
}
