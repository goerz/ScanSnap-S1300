// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// Names and saves the pages of a session, for a scan and for
/// `--reprocess` alike.
struct Finisher: Sendable {
    let settings: Settings
    /// The positional `OUTPUT`.
    let output: String?
    /// `--format` was given, so an extension does not change the format.
    let formatIsFixed: Bool
    let workingDirectory: URL
    let encoder: any ImageEncoder

    func fields(pages: Int, scanDate: Date) -> NameFields {
        NameFields(scanDate: scanDate, pages: pages, profile: settings.profileName)
    }

    /// A name typed at the prompt wins over `OUTPUT`, which wins over the
    /// `[name]` templates.
    func target(typed: String?, fields: NameFields) -> SaveTarget {
        if let typed {
            return SaveTarget.named(typed, bareNameDirectory: SaveTarget.outputDirectory(settings, workingDirectory: workingDirectory),
                                    workingDirectory: workingDirectory, format: settings.output.format,
                                    formatIsFixed: formatIsFixed)
        }
        if let output {
            return SaveTarget.named(output, bareNameDirectory: workingDirectory, workingDirectory: workingDirectory,
                                    format: settings.output.format, formatIsFixed: formatIsFixed)
        }
        return SaveTarget.proposed(fields, settings: settings, workingDirectory: workingDirectory)
    }

    /// The proposed name as the session shows it: the file name, and the
    /// number of files when there are several.
    func proposal(pages: Int, scanDate: Date) -> String {
        let fields = fields(pages: pages, scanDate: scanDate)
        let plan = target(typed: nil, fields: fields).plan(pageCount: pages, settings: settings, fields: fields)
        let first = plan.files[0].url.lastPathComponent
        return plan.files.count == 1 ? first : "\(first) and \(plan.files.count - 1) more"
    }

    /// Saves the pages; returns the files written.
    func save(_ pages: [(url: URL, resolution: Int)], scanDate: Date, typed: String?) throws(Saver.SaveError) -> [URL] {
        let fields = fields(pages: pages.count, scanDate: scanDate)
        let plan = target(typed: typed, fields: fields).plan(pageCount: pages.count, settings: settings, fields: fields)
        let metadata: PDFMetadata? = settings.output.pdf.metadata
            ? PDFMetadata(title: fields.title, keywords: [fields.sender, fields.kind].compactMap { $0 }, created: scanDate)
            : nil
        return try Saver(settings: settings, encoder: encoder).save(pages, plan: plan, metadata: metadata)
    }
}
