// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore
import ScanSnapImaging

/// Names and saves the pages of a session, for a scan and for
/// `--reprocess` alike.
struct Finisher: Sendable {
    let settings: Settings
    /// The positional `OUTPUT`.
    var output: String?
    /// `--format` was given, so an extension does not change the format.
    let formatIsFixed: Bool
    let workingDirectory: URL
    let encoder: any ImageEncoder
    /// The page processing; without it the raw pages are saved as scanned.
    var processor: PageProcessor?
    /// Text recognition, with `ocr.enabled`.
    var recognition: ProcessingQueue.Recognition?
    /// `ocr.refine = "math"`, where the model is there.
    var mathRefinement: MathRefinement?
    /// Why the model is not there, with `ocr.refine = "math"`.
    var mathUnavailable: String?
    /// The proposed name from the document and the destination; without
    /// it, the `[name]` templates with the always known fields.
    var naming: Naming?
    /// Opens saved files for `output.open`, returning those it could not
    /// open; nil opens nothing (tests).
    var opener: (@Sendable ([URL]) -> [URL])?

    func fields(pages: Int, scanDate: Date) -> NameFields {
        NameFields(scanDate: scanDate, pages: pages, profile: settings.profileName)
    }

    /// The proposal from `[name]`; nil while the naming waits for the
    /// extractor.
    func proposed(pages: Int, scanDate: Date) -> Naming.Proposal? {
        if let naming { return naming.proposal(pages: pages, scanDate: scanDate) }
        let fields = fields(pages: pages, scanDate: scanDate)
        let (stem, form) = NameBuilder(settings: settings.name).proposal(fields)
        let template = form == .fallback ? settings.name.fallback : settings.name.template
        return Naming.Proposal(stem: stem, template: template, fields: fields, form: "from the template \(template)")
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
        if let proposal = proposed(pages: fields.pages, scanDate: fields.scanDate) {
            return SaveTarget(directory: SaveTarget.outputDirectory(settings, workingDirectory: workingDirectory),
                              stem: proposal.stem, format: settings.output.format, template: proposal.template)
        }
        return SaveTarget.proposed(fields, settings: settings, workingDirectory: workingDirectory)
    }

    /// The proposed name as the session shows it: the file name, and the
    /// number of files when there are several.
    func proposal(pages: Int, scanDate: Date) -> String? {
        var note: String?
        if output == nil {
            guard let proposal = proposed(pages: pages, scanDate: scanDate) else { return nil }
            note = proposal.note
        }
        let fields = fields(pages: pages, scanDate: scanDate)
        let plan = target(typed: nil, fields: fields).plan(pageCount: pages, settings: settings, fields: fields)
        let first = plan.files[0].url.lastPathComponent
        let name = plan.files.count == 1 ? first : "\(first) and \(plan.files.count - 1) more"
        return note.map { "\(name) (\($0))" } ?? name
    }

    /// The proposed name as a name to type at the prompt, which saves to
    /// the same files: the file name, or for several files their stem and
    /// extension; with `OUTPUT`, the full path, since a bare typed name
    /// goes to `output.directory`.
    func editableProposal(pages: Int, scanDate: Date) -> String? {
        if output == nil, proposed(pages: pages, scanDate: scanDate) == nil { return nil }
        let fields = fields(pages: pages, scanDate: scanDate)
        let plan = target(typed: nil, fields: fields).plan(pageCount: pages, settings: settings, fields: fields)
        var url = plan.files[0].url
        if plan.files.count > 1 {
            // `stem-001.pdf`, the first of several files, is `stem.pdf`.
            let stem = url.deletingPathExtension().lastPathComponent
            if let dash = stem.lastIndex(of: "-"), stem[stem.index(after: dash)...].allSatisfy(\.isNumber) {
                url = url.deletingLastPathComponent()
                    .appending(path: String(stem[..<dash]) + "." + plan.format.fileExtension)
            }
        }
        return output == nil ? url.lastPathComponent : url.path
    }

    /// What a save wrote, for adding the text afterwards.
    struct Saved: Sendable {
        let files: [URL]
        let plan: OutputPlan
        let metadata: PDFMetadata?
    }

    /// Saves the pages; returns the files written. When another file takes
    /// the planned name first, the next free counter is used, unless the
    /// failed attempt left a file behind. `cancelled` is the saver's
    /// (`Saver.cancelled`): true stops the save, which leaves no file and
    /// throws a `SaveError` of kind `.cancelled`.
    func save(_ pages: [(url: URL, resolution: Int)], scanDate: Date, typed: String?,
              session: String? = nil, cancelled: @escaping @Sendable () -> Bool = { false }) throws(Saver.SaveError) -> Saved {
        var fields = fields(pages: pages.count, scanDate: scanDate)
        if typed == nil, output == nil, let proposal = proposed(pages: pages.count, scanDate: scanDate) {
            fields = proposal.fields
        }
        let target = target(typed: typed, fields: fields)
        var metadata: PDFMetadata? = settings.output.pdf.metadata
            ? PDFMetadata(title: fields.title, keywords: [fields.sender, fields.kind].compactMap { $0 }, created: scanDate)
            : nil
        metadata?.producer = "scansnap \(ScanSnapCommand.fullVersion)"
        let saver = Saver(settings: settings, encoder: encoder, cancelled: cancelled)
        var attempts = 0
        while true {
            let plan = target.plan(pageCount: pages.count, settings: settings, fields: fields)
            do {
                let files = try saver.save(pages, plan: plan, metadata: metadata, session: session)
                return Saved(files: files, plan: plan, metadata: metadata)
            } catch where error.kind == .exists && error.leftovers.isEmpty && attempts < 5 {
                attempts += 1
            }
        }
    }

    /// Adds the recognized text to what `save` wrote: the PDF text layer
    /// and the sidecar files. Returns what it wrote. `cancelled` true
    /// stops it, which leaves the saved files as they were and throws a
    /// `SaveError` of kind `.cancelled`.
    func addText(_ texts: [PageText?], pages: [(url: URL, resolution: Int)], to saved: Saved,
                 session: String? = nil, lock: NSLock = NSLock(),
                 cancelled: @escaping @Sendable () -> Bool = { false }) throws(Saver.SaveError) -> Saver.AddedText {
        try Saver(settings: settings, encoder: encoder, cancelled: cancelled).addText(texts, pages: pages, plan: saved.plan,
                                                               metadata: saved.metadata, session: session, lock: lock)
    }

    /// The directories a save may go to without a typed name: problems
    /// there are found before the scanner is touched.
    func checkDestination() throws(ExitError) {
        var directories = [SaveTarget.outputDirectory(settings, workingDirectory: workingDirectory)]
        if output != nil {
            directories.append(target(typed: nil, fields: fields(pages: 1, scanDate: Date())).directory)
        }
        for directory in directories {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw ExitError(.usage, "the output directory \(directory.path) does not exist")
            }
            guard FileManager.default.isWritableFile(atPath: directory.path) else {
                throw ExitError(.usage, "the output directory \(directory.path) is not writable")
            }
        }
    }
}
