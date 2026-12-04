// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The files one save writes, and which pages go into each.
public struct OutputPlan: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public let url: URL
        public let pages: Range<Int>
    }

    public let format: Settings.Format
    public let files: [File]

    /// Splits `pageCount` pages into files named after `stem` in
    /// `directory`. PDF and TIFF hold every page in one file, or `split`
    /// pages per file; JPEG and PNG hold one page each. Several files are
    /// numbered `stem-001.ext`; a single file is `stem.ext`.
    public init(directory: URL, stem: String, format: Settings.Format, pageCount: Int, split: Int, counterDigits: Int) {
        self.format = format
        let perFile = switch format {
        case .pdf, .tiff: split > 0 ? split : max(pageCount, 1)
        case .jpeg, .png: 1
        }
        let count = max(1, (pageCount + perFile - 1) / perFile)
        files = (0..<count).map { i in
            let name = count == 1 ? stem : stem + "-" + Self.padded(i + 1, counterDigits)
            return File(url: directory.appending(path: name + "." + format.fileExtension),
                        pages: (i * perFile)..<min(pageCount, (i + 1) * perFile))
        }
    }

    static func padded(_ n: Int, _ digits: Int) -> String {
        let text = String(n)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }

    /// Whether any of the files exists already, or a file of the same name
    /// with one of `companions` as its extension (a text sidecar).
    public func collides(companions: [String] = [], fileManager: FileManager = .default) -> Bool {
        files.contains { file in
            fileManager.fileExists(atPath: file.url.path) || companions.contains { ext in
                fileManager.fileExists(atPath: file.url.deletingPathExtension().appendingPathExtension(ext).path)
            }
        }
    }
}
