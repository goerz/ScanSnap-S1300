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
    /// A descriptor of the folder holding an exclusive `flock` while the
    /// session runs, so that the cleanup of a concurrent run passes it by.
    private var lockDescriptor: Int32 = -1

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
                folder.holdFolder()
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

    deinit { unlock() }

    private func holdFolder() {
        // Close-on-exec: a child process (a test running alongside, a tool
        // started by the session) must not inherit the lock and hold the
        // folder after the session let it go.
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            lockDescriptor = fd
        } else {
            close(fd)
        }
    }

    /// Releases the folder for cleanup by later runs.
    public func unlock() {
        guard lockDescriptor >= 0 else { return }
        close(lockDescriptor)
        lockDescriptor = -1
    }

    /// A hold on an existing session folder, for a run that works on it
    /// (`--reprocess`): while it lasts, the cleanup of other runs passes
    /// the folder by. Nil when another run holds it already, which protects
    /// it as well.
    public final class Hold: Sendable {
        private let descriptor: Int32

        public init?(_ url: URL) {
            let fd = open(url.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                return nil
            }
            descriptor = fd
        }

        deinit { close(descriptor) }
    }

    /// Whether a running session holds the folder. A process being started
    /// shares every descriptor of its parent until its exec, close-on-exec
    /// ones included, so a folder released a moment ago can read as held
    /// while its run starts a process; the cleanup then leaves it to a
    /// later run, which is the safe way to err.
    static func isInUse(_ url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    /// When a session folder was created, from its name
    /// (`YYYY-MM-DD-HHMMSS`, maybe with `-N`). Nil for any other name, which
    /// the cleanup never touches.
    public static func creationDate(ofFolderNamed name: String) -> Date? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 4 || parts.count == 5,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2, parts[3].count == 6,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
        else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.date(from: parts[0...3].joined(separator: "-"))
    }

    /// Removes the session folders under `root` created more than `age`
    /// before `now`, except `keeping` and those a running session holds.
    /// Returns the folders removed.
    @discardableResult
    public static func removeExpired(root: URL = defaultRoot, olderThan age: TimeSpan, now: Date = Date(),
                                     keeping: URL? = nil) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let kept = keeping?.standardizedFileURL.resolvingSymlinksInPath().path
        var removed: [URL] = []
        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let created = creationDate(ofFolderNamed: url.lastPathComponent),
                  now.timeIntervalSince(created) > age.seconds,
                  url.standardizedFileURL.resolvingSymlinksInPath().path != kept,
                  !isInUse(url)
            else { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil { removed.append(url) }
        }
        return removed
    }

    /// Facts about the scanner and the scan for the `[session]` table.
    public func describe(_ values: [String: TOMLValue]) {
        lock.withLock { header.merge(values) { $1 } }
    }

    /// The file name of a page: `sheet-001-front.ppm`.
    public static func fileName(sheet: Int, side: Side) -> String {
        String(format: "sheet-%03d-%@.ppm", sheet, side.rawValue)
    }

    /// Records a batch: the state of acquisition that the raw pages depend
    /// on (calibration version, targets, resolution, power, firmware), so
    /// that a stored correction can tell whether it fits them, and what the
    /// calibration found.
    public func recordBatch(_ batch: Int, calibration: CalibrationReport?, targets: CalibrationTargets,
                            resolution: Int, usbPower: Bool, started: Date = Date()) {
        var t: [String: TOMLValue] = [
            "batch": .integer(Int64(batch)),
            "started": .string(ISO8601DateFormatter().string(from: started)),
            "calibration_version": .integer(Int64(Acquisition.calibrationVersion)),
            "white_target": .array(targets.white.map { .float($0) }),
            "channel_balance": .array(targets.channelBalance.map { .float($0) }),
            "resolution": .integer(Int64(resolution)),
            "power": .string(usbPower ? "usb" : "ac"),
            "firmware_md5": .string(Firmware.md5),
        ]
        if let c = calibration {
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
    /// files, which exist once `waitUntilWritten` returns. A page is
    /// written under a temporary name and renamed when complete, and its
    /// record is added only then, so `session.toml` never lists a page that
    /// is missing or cut short, whenever the run stops.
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
            queue.async {
                do {
                    try Self.writePPM(page, to: file)
                    self.lock.withLock { self.records.append(record) }
                } catch {
                    self.lock.withLock { self.errors.append("\(name): \(error.localizedDescription)") }
                }
            }
        }
        queue.async { self.writeRecordLogged() }
        return urls
    }

    /// The first write that failed so far, without waiting for those queued.
    public var firstError: String? {
        lock.withLock { errors.first }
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
        table(header, order: ["created", "scansnap", "model", "power", "resolution", "native_resolution", "front_lead_in_lines"])
        for b in batches {
            lines += ["", "[[session.batch]]"]
            table(b, order: ["batch", "started", "calibration_version", "white_target", "channel_balance", "resolution", "power", "firmware_md5"])
        }
        for r in records {
            lines += ["", "[[session.page]]"]
            table(r, order: ["file", "batch", "sheet", "side", "width", "height", "resolution"])
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Binary PPM (P6), 8 bits per channel. Written from the page's own
    /// buffer, without a copy, under a temporary name that is renamed once
    /// the file is complete.
    static func writePPM(_ page: PageBuffer, to url: URL) throws {
        let partial = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).partial")
        do {
            try Data(PPMHeader.text(width: page.width, height: page.height).utf8).write(to: partial)
            let handle = try FileHandle(forWritingTo: partial)
            try handle.seekToEnd()
            try page.withPixels { try handle.write(contentsOf: UnsafeRawBufferPointer($0)) }
            try handle.close()
            guard rename(partial.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }
}
