// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// Where a document goes: a directory, a file name without extension, and
/// a format, before collision counters.
public struct SaveTarget: Equatable, Sendable {
    public var directory: URL
    public var stem: String
    public var format: Settings.Format
    /// The template the stem came from, when it came from `[name]`; with
    /// `{n}` in it, a collision renders the template with the next counter
    /// instead of appending one.
    public var template: NameTemplate?

    public init(directory: URL, stem: String, format: Settings.Format, template: NameTemplate? = nil) {
        self.directory = directory
        self.stem = stem
        self.format = format
        self.template = template
    }

    /// The proposed name from `[name]`, in `output.directory`.
    public static func proposed(_ fields: NameFields, settings: Settings, workingDirectory: URL) -> SaveTarget {
        let (stem, template) = NameBuilder(settings: settings.name).name(fields)
        return SaveTarget(directory: outputDirectory(settings, workingDirectory: workingDirectory),
                          stem: stem, format: settings.output.format, template: template)
    }

    /// A name typed at the prompt (`bareNameDirectory` is `output.directory`)
    /// or given as `OUTPUT` (the working directory).
    public static func named(_ input: String, bareNameDirectory: URL, workingDirectory: URL,
                             format: Settings.Format, formatIsFixed: Bool) -> SaveTarget {
        let target = OutputName.resolve(input, bareNameDirectory: bareNameDirectory, workingDirectory: workingDirectory,
                                        format: format, formatIsFixed: formatIsFixed)
        return SaveTarget(directory: target.url.deletingLastPathComponent(),
                          stem: target.url.deletingPathExtension().lastPathComponent, format: target.format)
    }

    /// `output.directory` with `~` expanded and `.` as the working directory.
    public static func outputDirectory(_ settings: Settings, workingDirectory: URL) -> URL {
        PathExpansion.url(for: settings.output.directory, relativeTo: workingDirectory)
    }

    /// The file names, with a counter when a file of the plan exists and
    /// overwriting is off. The counter is chosen for every file the save
    /// writes under the name, the text sidecars included, so that
    /// `doc.txt` alone moves the document to `doc_002.pdf` with
    /// `doc_002.txt`.
    public func plan(pageCount: Int, settings: Settings, fields: NameFields,
                     fileManager: FileManager = .default) -> OutputPlan {
        let digits = settings.name.counterDigits
        let companions = settings.ocr.enabled && settings.ocr.sidecar != .off ? [settings.ocr.sidecar.rawValue] : []
        func plan(_ stem: String) -> OutputPlan {
            OutputPlan(directory: directory, stem: stem, format: format, pageCount: pageCount,
                       split: settings.output.split, counterDigits: digits)
        }
        let first = plan(stem)
        guard !settings.output.overwrite, first.collides(companions: companions, fileManager: fileManager) else {
            return first
        }
        let builder = NameBuilder(settings: settings.name)
        for counter in 2..<100_000 {
            let stem: String
            if let template, template.fields.contains(.n),
               let rendered = builder.render(template, fields, counter: counter) {
                stem = rendered
            } else {
                stem = self.stem + settings.name.separator + builder.counterText(counter)
            }
            let candidate = plan(stem)
            if !candidate.collides(companions: companions, fileManager: fileManager) { return candidate }
        }
        return first
    }
}

/// Writes the pages of a session as a document or as image files. Pages
/// are read, converted, and encoded one at a time, and each file is written
/// under a temporary name and moved into place, so an interrupted save
/// leaves no partial file under the final name. The files are moved once
/// all are written, and a save that fails while moving them takes back the
/// ones it moved: no partial set of files is left.
public struct Saver: Sendable {
    public let settings: Settings
    public let encoder: any ImageEncoder
    /// Asked before each page is encoded and before each file is moved
    /// into place: true cancels the save or the text pass, which then
    /// leaves no file of its own behind (see `save` and `addText`) and
    /// throws a `SaveError` of kind `.cancelled`. Called on the saving
    /// thread, so it must be quick and safe to call from any thread.
    public let cancelled: @Sendable () -> Bool
    /// For tests: the bytes a PDF takes before writing it fails as on a
    /// full volume.
    var volumeCapacity: Int?

    public init(settings: Settings, encoder: any ImageEncoder, cancelled: @escaping @Sendable () -> Bool = { false }) {
        self.settings = settings
        self.encoder = encoder
        self.cancelled = cancelled
    }

    public struct SaveError: Error, CustomStringConvertible, Sendable {
        public enum Kind: Sendable, Equatable {
            /// The raw pages could not be read or encoded, or the session
            /// folder could not hold the encoder's temporary files.
            case source
            /// The destination failed: a missing or unwritable directory,
            /// a full or vanished volume. Another name may work.
            case destination
            /// A file took the name between planning and saving.
            case exists
            /// `Saver.cancelled` said so.
            case cancelled
        }

        public let message: String
        public var kind: Kind = .source
        /// Files the failed save could not remove again: its own files under
        /// a final or a temporary name. The message names them.
        public var leftovers: [URL] = []
        public var description: String { message }

        public init(message: String, kind: Kind = .source, leftovers: [URL] = []) {
            self.message = message
            self.kind = kind
            self.leftovers = leftovers
        }

        /// The error with `leftovers` added and named in the message.
        func leaving(_ files: [URL]) -> SaveError {
            guard !files.isEmpty else { return self }
            let names = files.map(\.path).joined(separator: ", ")
            return SaveError(message: "\(message); could not remove \(names)", kind: kind, leftovers: leftovers + files)
        }
    }

    /// The page as the output mode wants it. Processed pages arrive in
    /// their final kind, which this leaves alone; a page saved as scanned
    /// (its processing failed) is reduced here, and `auto` keeps it as is.
    public func prepare(_ page: RasterPage) -> RasterPage {
        switch settings.image.mode {
        case .auto, .color: page
        case .gray: page.toGray()
        case .mono: page.binarized(settings.image.binarize, threshold: settings.image.threshold)
        }
    }

    /// The page as it is stored: with `output.color_resolution` below the
    /// page's resolution, a gray or color page is reduced to it by
    /// averaging, and a gray page with `image.depth` below 8 is rounded to
    /// its levels again. Mono pages keep their resolution. Recognition has
    /// read the page at its full resolution by now.
    public func stored(_ page: RasterPage) -> RasterPage {
        guard let resolution = settings.output.colorResolution, page.kind != .mono, resolution < page.resolution else {
            return page
        }
        return page.reduced(to: resolution).quantized(bits: settings.image.depth)
    }

    /// Saves `pages` (raw page files with their resolution) to `plan`.
    /// Returns the files written.
    /// `session` is recorded in every file, for `--reprocess`.
    /// On failure or when cancelled, the files this save moved into place
    /// are removed again, a file it replaced (`output.overwrite`) gets its
    /// previous version back, and the temporary files are removed; the
    /// error names any of them it could not remove.
    public func save(_ pages: [(url: URL, resolution: Int)], plan: OutputPlan,
                     metadata: PDFMetadata?, session: String? = nil) throws(SaveError) -> [URL] {
        guard !pages.isEmpty else { throw SaveError(message: "no pages to save") }
        guard plan.files.last?.pages.upperBound == pages.count else {
            throw SaveError(message: "the output plan is for \(plan.files.last?.pages.upperBound ?? 0) pages, not \(pages.count)")
        }
        let directory = plan.files[0].url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SaveError(message: "the directory \(directory.path) does not exist", kind: .destination)
        }
        var temporaries: [URL] = []
        var placement = Placement()
        do throws(SaveError) {
            for file in plan.files {
                let temporary = Self.temporary(for: file.url)
                temporaries.append(temporary)
                let slice = Array(pages[file.pages])
                switch plan.format {
                case .pdf: try writePDF(slice, to: temporary, metadata: metadata, session: session)
                case .jpeg, .png, .tiff: try writeImages(slice, to: temporary, format: plan.format, session: session)
                }
            }
            for (file, temporary) in zip(plan.files, temporaries) {
                try checkCancelled()
                try placement.place(temporary, at: file.url, replacing: settings.output.overwrite)
            }
        } catch {
            let left = placement.undo()
            throw error.leaving(left + Self.remove(temporaries.filter { !placement.previousVersions.contains($0) }))
        }
        placement.commit()
        return plan.files.map(\.url)
    }

    /// What a text pass wrote.
    public struct AddedText: Sendable {
        /// The sidecar files written.
        public var sidecars: [URL] = []
        /// The sidecars that could not be written, such as one whose name
        /// a file took after the save. The PDFs have their text layer all
        /// the same.
        public var failedSidecars: [(url: URL, error: SaveError)] = []
    }

    /// Adds the text of the pages to files `save` wrote from `plan`: each
    /// PDF is written again with its text layer and replaces the file
    /// without text, and with `ocr.sidecar`, the text goes to a file of the
    /// same name next to it. `texts` holds one entry per page, nil where a
    /// page has no text.
    /// Every file is written under its temporary name first; then all are
    /// moved into place while holding `lock`, so that whoever else holds it
    /// (an interrupt) sees the files either all before or all after. A
    /// failure of a PDF or a cancellation leaves the files as they were,
    /// without the new text, and no temporary file. A sidecar that cannot
    /// be written does not keep the text from the PDFs: it is listed in
    /// `failedSidecars`, and its temporary file is removed.
    public func addText(_ texts: [PageText?], pages: [(url: URL, resolution: Int)], plan: OutputPlan,
                        metadata: PDFMetadata?, session: String? = nil,
                        lock: NSLock = NSLock()) throws(SaveError) -> AddedText {
        guard texts.count == pages.count else {
            throw SaveError(message: "text for \(texts.count) pages, not \(pages.count)")
        }
        // A PDF replaces what is there whatever `output.overwrite` says: it
        // is this tool's own, just written. A sidecar follows the setting.
        var documents: [(temporary: URL, final: URL)] = []
        var sidecars: [(temporary: URL, final: URL)] = []
        var result = AddedText()
        var placement = Placement()
        do throws(SaveError) {
            for file in plan.files {
                let slice = Array(texts[file.pages])
                if plan.format == .pdf, slice.contains(where: { $0.map { !$0.isEmpty } ?? false }) {
                    let temporary = Self.temporary(for: file.url)
                    documents.append((temporary, file.url))
                    try writePDF(Array(pages[file.pages]), to: temporary, metadata: metadata, session: session, texts: slice)
                }
                let sidecar: (ext: String, text: String)? = switch settings.ocr.sidecar {
                case .off: nil
                case .txt: ("txt", TextSidecar.plain(slice))
                case .md: ("md", TextSidecar.markdown(slice))
                }
                if let sidecar {
                    try checkCancelled()
                    let url = file.url.deletingPathExtension().appendingPathExtension(sidecar.ext)
                    let temporary = Self.temporary(for: url)
                    do {
                        try Data(sidecar.text.utf8).write(to: temporary)
                        sidecars.append((temporary, url))
                    } catch {
                        let failure = SaveError(message: "cannot write \(url.path): \(error.localizedDescription)",
                                                kind: .destination)
                        result.failedSidecars.append((url, failure.leaving(Self.remove([temporary]))))
                    }
                }
            }
            lock.lock()
            defer { lock.unlock() }
            do throws(SaveError) {
                for move in documents {
                    try checkCancelled()
                    try placement.place(move.temporary, at: move.final, replacing: true)
                }
                for move in sidecars {
                    try checkCancelled()
                    do throws(SaveError) {
                        try placement.place(move.temporary, at: move.final, replacing: settings.output.overwrite)
                        result.sidecars.append(move.final)
                    } catch {
                        result.failedSidecars.append((move.final, error.leaving(Self.remove([move.temporary]))))
                    }
                }
            } catch {
                throw error.leaving(placement.undo())
            }
            placement.commit()
        } catch {
            let temporaries = (documents + sidecars).map(\.temporary)
            throw error.leaving(Self.remove(temporaries.filter { !placement.previousVersions.contains($0) }))
        }
        return result
    }

    /// The name a file is written under until it is complete: hidden, next
    /// to it, and of this process.
    public static func temporary(for url: URL) -> URL {
        url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).scansnap-\(getpid())")
    }

    private func load(_ page: (url: URL, resolution: Int)) throws(SaveError) -> RasterPage {
        do {
            return prepare(try RasterPage.readPPM(page.url, resolution: page.resolution))
        } catch {
            throw SaveError(message: error.message)
        }
    }

    private func writePDF(_ pages: [(url: URL, resolution: Int)], to url: URL, metadata: PDFMetadata?,
                          session: String?, texts: [PageText?] = []) throws(SaveError) {
        do {
            let writer = try PDFWriter(url: url, capacity: volumeCapacity)
            for (index, source) in pages.enumerated() {
                try checkCancelled()
                // The page keeps its size in points, which the text layer
                // is placed in, whatever resolution its image is stored at.
                let page = try load(source)
                try writer.addPage(try pdfImage(stored(page)), widthPoints: page.widthPoints, heightPoints: page.heightPoints,
                                   text: index < texts.count ? texts[index] : nil)
            }
            try writer.finish(metadata: metadata, session: session)
        } catch let error as PDFWriter.WriteError {
            throw SaveError(message: "\(url.deletingLastPathComponent().path): \(error.message)", kind: .destination)
        } catch let error as SaveError {
            throw error
        } catch {
            throw SaveError(message: "\(error)")
        }
    }

    /// The page as a PDF image stream: JPEG or Flate for gray and color
    /// pages, Group 4 or Flate for mono pages.
    func pdfImage(_ page: RasterPage) throws(SaveError) -> PDFImage {
        let gray = page.kind != .rgb
        // Fewer bits than 8 rule out JPEG: Flate on the packed samples.
        let depth = settings.image.depth
        if page.kind == .gray && depth < 8 {
            let packed = page.packedGray(bits: depth)
            return PDFImage(width: page.width, height: page.height, gray: true, bitsPerComponent: depth,
                            filter: .flate, data: Zlib.compress(packed.data))
        }
        if page.kind != .mono && settings.output.pdf.colorCompression == .jpeg {
            do {
                let data = try encoder.jpeg(page, quality: settings.output.pdf.quality)
                return PDFImage(width: page.width, height: page.height, gray: gray, bitsPerComponent: 8, filter: .dct, data: data)
            } catch {
                throw SaveError(message: error.message)
            }
        }
        if page.kind == .mono && settings.output.pdf.monoCompression == .g4 {
            return PDFImage(width: page.width, height: page.height, gray: true, bitsPerComponent: 1,
                            filter: .ccittG4, data: Data(Group4.encode(page)))
        }
        return PDFImage(width: page.width, height: page.height, gray: gray, bitsPerComponent: page.bitsPerComponent,
                        filter: .flate, data: Zlib.compress(page.pixels))
    }

    /// Writes an image file of `pages`, loaded one at a time as the encoder
    /// asks for them, so that a long TIFF never holds them all. The encoder
    /// keeps its temporary files in the folder of the pages.
    private func writeImages(_ pages: [(url: URL, resolution: Int)], to url: URL, format: Settings.Format,
                             session: String?) throws(SaveError) {
        var loadFailure: SaveError?
        do {
            try encoder.write(pageCount: pages.count, to: url, format: format,
                              options: ImageFileOptions(jpegQuality: settings.output.jpegQuality,
                                                        tiffCompression: settings.output.tiffCompression, session: session,
                                                        scratchDirectory: pages.first?.url.deletingLastPathComponent())) {
                (index: Int) throws(EncodeError) -> RasterPage in
                do throws(SaveError) {
                    try checkCancelled()
                    let page = stored(try load(pages[index]))
                    // JPEG has no 1-bit form: mono pages are written as gray.
                    return format == .jpeg && page.kind == .mono ? page.expandedToGray() : page
                } catch {
                    loadFailure = error
                    throw EncodeError(error.message)
                }
            }
        } catch {
            if let loadFailure { throw loadFailure }
            // Another name would not help.
            if error.scratch { throw SaveError(message: error.message) }
            // The pages encoded for the PDF path already; here a failure is
            // almost always the destination.
            throw SaveError(message: "\(url.deletingLastPathComponent().path): \(error.message)", kind: .destination)
        }
    }

    private func checkCancelled() throws(SaveError) {
        if cancelled() { throw SaveError(message: "cancelled", kind: .cancelled) }
    }

    /// Removes the files that exist of `urls`; returns those it could not.
    private static func remove(_ urls: [URL]) -> [URL] {
        urls.filter { unlink($0.path) != 0 && errno != ENOENT }
    }
}

/// The files one save or text pass moved into place, so that a failure can
/// take them back: a file that was not there is removed again, and a file
/// that was replaced gets its previous version back. The previous version
/// waits under the temporary name until `commit`.
struct Placement {
    enum Move {
        /// The name was free.
        case created(URL)
        /// The file there was exchanged for the new one in one step; its
        /// previous version is under the temporary name.
        case exchanged(URL, previous: URL)
        /// The file there was replaced without keeping its previous
        /// version, on a volume that cannot exchange files.
        case replaced(URL)
    }

    private(set) var moves: [Move] = []

    /// Moves a finished file into place: where a file of the name exists,
    /// only when `replacing`, and then in one step.
    mutating func place(_ temporary: URL, at final: URL, replacing: Bool) throws(Saver.SaveError) {
        // A file that vanishes between the attempts is tried again, a few
        // times.
        for _ in 0..<3 {
            if renamex_np(temporary.path, final.path, UInt32(RENAME_EXCL)) == 0 {
                moves.append(.created(final))
                return
            }
            let error = errno
            guard error == EEXIST, replacing else {
                if replacing && (error == ENOTSUP || error == EINVAL) { break }
                if error == ENOTSUP || error == EINVAL { return try placeNew(temporary, at: final) }
                throw Self.failure(final, error)
            }
            // Only a file or a link is exchanged: a folder of the name fails
            // as `rename` would have it.
            var info = stat()
            if lstat(final.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG || info.st_mode & S_IFMT == S_IFLNK {
                if renamex_np(temporary.path, final.path, UInt32(RENAME_SWAP)) == 0 {
                    moves.append(.exchanged(final, previous: temporary))
                    return
                }
                if errno == ENOENT { continue }
                if errno != ENOTSUP && errno != EINVAL { throw Self.failure(final, errno) }
            }
            break
        }
        let existed = access(final.path, F_OK) == 0
        guard rename(temporary.path, final.path) == 0 else { throw Self.failure(final, errno) }
        moves.append(existed ? .replaced(final) : .created(final))
    }

    /// Moves a file into place where none of the name may be, on a volume
    /// that cannot rename exclusively (SMB, exFAT): a hard link fails when
    /// the name is taken, and where links are not supported either, the
    /// name is checked just before the move.
    private mutating func placeNew(_ temporary: URL, at final: URL) throws(Saver.SaveError) {
        if link(temporary.path, final.path) == 0 {
            unlink(temporary.path)
            moves.append(.created(final))
            return
        }
        if errno == EEXIST || access(final.path, F_OK) == 0 { throw Self.failure(final, EEXIST) }
        guard rename(temporary.path, final.path) == 0 else { throw Self.failure(final, errno) }
        moves.append(.created(final))
    }

    private static func failure(_ final: URL, _ error: Int32) -> Saver.SaveError {
        let exists = error == EEXIST
        return Saver.SaveError(message: "cannot save \(final.path): \(exists ? "it exists" : String(cString: strerror(error)))",
                               kind: exists ? .exists : .destination)
    }

    /// Takes the moves back, the last first. Returns the files it could not
    /// remove or restore: a file replaced without its previous version
    /// stays, since removing it would leave neither.
    func undo() -> [URL] {
        var left: [URL] = []
        for move in moves.reversed() {
            switch move {
            case let .created(url):
                if unlink(url.path) != 0 && errno != ENOENT { left.append(url) }
            case let .exchanged(url, previous):
                if renamex_np(previous.path, url.path, UInt32(RENAME_SWAP)) == 0 {
                    if unlink(previous.path) != 0 && errno != ENOENT { left.append(previous) }
                } else {
                    left += [url, previous]
                }
            case let .replaced(url):
                left.append(url)
            }
        }
        return left
    }

    /// Where the previous versions of the files exchanged wait.
    var previousVersions: [URL] {
        moves.compactMap { if case let .exchanged(_, previous) = $0 { previous } else { nil } }
    }

    /// Removes the previous versions of the files exchanged.
    func commit() {
        for previous in previousVersions { unlink(previous.path) }
    }
}

extension RasterPage {
    /// A 1-bit page as 8-bit gray, black 0 and white 255.
    func expandedToGray() -> RasterPage {
        guard kind == .mono else { return self }
        var gray = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width where pixels[y * bytesPerRow + x / 8] & (0x80 >> UInt8(x % 8)) != 0 {
                gray[y * width + x] = 255
            }
        }
        return RasterPage(kind: .gray, width: width, height: height, resolution: resolution, pixels: gray)
    }
}
