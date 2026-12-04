// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// A session folder read back from disk, for `--reprocess`: its pages in
/// the order they were scanned.
public struct SessionRecord: Sendable {
    public struct Page: Equatable, Sendable {
        public let file: URL
        public let batch: Int
        public let sheet: Int
        public let side: Side
        public let width: Int
        public let height: Int
        public let resolution: Int
    }

    public struct ReadError: Error, CustomStringConvertible, Sendable {
        public let message: String
        /// A raw page is missing, cut short, or too long; the rest of the
        /// record could be read.
        public var damagedPage = false
        public var description: String { message }
    }

    /// A page the record lists that cannot be read as recorded.
    public struct Damage: Sendable {
        public let page: Page
        public let reason: String
    }

    public let url: URL
    public let pages: [Page]
    /// The pages left out, with `skippingDamaged`.
    public var damaged: [Damage] = []
    /// When the first batch started (the first sheet went in), or when the
    /// session began for folders that do not record it.
    public let scanDate: Date?

    /// Reads `session.toml` in `url` and checks that every page it lists is
    /// there with the size it records. A page that is not is an error, or
    /// with `skippingDamaged` is left out and listed in `damaged`.
    public static func read(_ url: URL, skippingDamaged: Bool = false) throws(ReadError) -> SessionRecord {
        let tomlURL = url.appending(path: "session.toml")
        guard let text = try? String(contentsOf: tomlURL, encoding: .utf8) else {
            throw ReadError(message: "\(url.path) is not a session folder (no readable session.toml)")
        }
        let table: [String: TOMLValue]
        do {
            table = try TOMLReader.parse(text)
        } catch {
            throw ReadError(message: "\(tomlURL.path) is not valid TOML: \(error.message)")
        }
        guard case let .table(session)? = table["session"] else {
            throw ReadError(message: "\(tomlURL.path) has no [session] table")
        }
        guard case let .array(records) = session["page"] ?? .array([]) else {
            throw ReadError(message: "\(tomlURL.path): session.page is not a list of pages")
        }
        var pages: [Page] = []
        var damaged: [Damage] = []
        for (i, record) in records.enumerated() {
            let where_ = "\(tomlURL.path), page \(i + 1)"
            guard case let .table(r) = record else { throw ReadError(message: "\(where_) is not a table") }
            func int(_ key: String) throws(ReadError) -> Int {
                guard case let .integer(v)? = r[key] else { throw ReadError(message: "\(where_) has no integer \(key)") }
                return Int(v)
            }
            guard case let .string(file)? = r["file"], !file.contains("/"), !file.hasPrefix(".") else {
                throw ReadError(message: "\(where_) has no plain file name")
            }
            guard case let .string(sideName)? = r["side"], let side = Side(rawValue: sideName) else {
                throw ReadError(message: "\(where_) has no side (front or back)")
            }
            let page = Page(file: url.appending(path: file), batch: try int("batch"), sheet: try int("sheet"), side: side,
                            width: try int("width"), height: try int("height"), resolution: try int("resolution"))
            let expected = PPMHeader.length(width: page.width, height: page.height) + page.width * page.height * 3
            let damage: String? = if let size = (try? FileManager.default.attributesOfItem(atPath: page.file.path))?[.size] as? Int {
                size == expected ? nil : "has \(size) bytes, expected \(expected) for \(page.width) x \(page.height)"
            } else {
                "is missing"
            }
            if let damage {
                guard skippingDamaged else { throw ReadError(message: "\(page.file.path) \(damage)", damagedPage: true) }
                damaged.append(Damage(page: page, reason: damage))
                continue
            }
            pages.append(page)
        }
        var scanDate: Date?
        if case let .array(batches)? = session["batch"], case let .table(first)? = batches.first,
           case let .string(started)? = first["started"] {
            scanDate = ISO8601DateFormatter().date(from: started)
        }
        if scanDate == nil, case let .string(created)? = session["created"] {
            scanDate = ISO8601DateFormatter().date(from: created)
        }
        return SessionRecord(url: url, pages: pages, damaged: damaged, scanDate: scanDate)
    }
}

extension SessionRecord {
    /// Appends the files a save wrote to `session.toml`, as `[[saved]]`
    /// tables, so that the folder says where its pages went. The record is
    /// no longer rewritten once the scan is over, so appending is safe.
    public static func appendSaved(_ files: [URL], to folder: URL, date: Date = Date()) {
        let url = folder.appending(path: "session.toml")
        let stamp = ISO8601DateFormatter().string(from: date)
        var text = ""
        for file in files {
            text += "\n[[saved]]\nfile = \(TOMLValue.string(file.path).tomlLiteral)\nsaved = \(TOMLValue.string(stamp).tomlLiteral)\n"
        }
        // One write in append mode: two runs saving the same session
        // (two --reprocess at once) add their tables one after the other
        // instead of writing over each other.
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }
}

/// The header `SessionFolder` writes before a page's pixels.
enum PPMHeader {
    static func text(width: Int, height: Int) -> String { "P6\n\(width) \(height)\n255\n" }
    static func length(width: Int, height: Int) -> Int { text(width: width, height: height).utf8.count }
}
