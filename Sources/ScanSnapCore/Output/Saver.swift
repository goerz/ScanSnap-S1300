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
    /// overwriting is off.
    public func plan(pageCount: Int, settings: Settings, fields: NameFields,
                     fileManager: FileManager = .default) -> OutputPlan {
        let digits = settings.name.counterDigits
        func plan(_ stem: String) -> OutputPlan {
            OutputPlan(directory: directory, stem: stem, format: format, pageCount: pageCount,
                       split: settings.output.split, counterDigits: digits)
        }
        let first = plan(stem)
        guard !settings.output.overwrite, first.collides(fileManager: fileManager) else { return first }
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
            if !candidate.collides(fileManager: fileManager) { return candidate }
        }
        return first
    }
}

/// Writes the pages of a session as a document or as image files. Pages
/// are read, converted, and encoded one at a time, and each file is written
/// under a temporary name and moved into place, so an interrupted save
/// leaves no partial file under the final name.
public struct Saver: Sendable {
    public let settings: Settings
    public let encoder: any ImageEncoder
    /// For tests: the bytes a PDF takes before writing it fails as on a
    /// full volume.
    var volumeCapacity: Int?

    public init(settings: Settings, encoder: any ImageEncoder) {
        self.settings = settings
        self.encoder = encoder
    }

    public struct SaveError: Error, CustomStringConvertible, Sendable {
        public enum Kind: Sendable, Equatable {
            /// The raw pages could not be read or encoded.
            case source
            /// The destination failed: a missing or unwritable directory,
            /// a full or vanished volume. Another name may work.
            case destination
            /// A file took the name between planning and saving.
            case exists
        }

        public let message: String
        public var kind: Kind = .source
        public var description: String { message }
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
        var written: [(temporary: URL, final: URL)] = []
        do throws(SaveError) {
            for file in plan.files {
                let temporary = Self.temporary(for: file.url)
                written.append((temporary, file.url))
                let slice = Array(pages[file.pages])
                switch plan.format {
                case .pdf: try writePDF(slice, to: temporary, metadata: metadata, session: session)
                case .jpeg, .png, .tiff: try writeImages(slice, to: temporary, format: plan.format, session: session)
                }
            }
            for (temporary, final) in written {
                try move(temporary, to: final)
            }
        } catch {
            for (temporary, _) in written { try? FileManager.default.removeItem(at: temporary) }
            throw error
        }
        return written.map(\.final)
    }

    /// Adds the text of the pages to files `save` wrote from `plan`: each
    /// PDF is written again with its text layer and replaces the file
    /// without text in one step, and with `ocr.sidecar`, the text goes to a
    /// file of the same name next to it. `texts` holds one entry per page,
    /// nil where a page has no text. Returns the sidecar files written.
    /// Each replacement happens while holding `lock`, so that whoever else
    /// holds it (an interrupt) sees every file either before or after.
    public func addText(_ texts: [PageText?], pages: [(url: URL, resolution: Int)], plan: OutputPlan,
                        metadata: PDFMetadata?, session: String? = nil, lock: NSLock = NSLock()) throws(SaveError) -> [URL] {
        guard texts.count == pages.count else {
            throw SaveError(message: "text for \(texts.count) pages, not \(pages.count)")
        }
        var sidecars: [URL] = []
        for file in plan.files {
            let slice = Array(texts[file.pages])
            if plan.format == .pdf, slice.contains(where: { $0.map { !$0.isEmpty } ?? false }) {
                let temporary = Self.temporary(for: file.url)
                do throws(SaveError) {
                    try writePDF(Array(pages[file.pages]), to: temporary, metadata: metadata, session: session, texts: slice)
                    // The file is this tool's own, just written: it is replaced
                    // whatever `output.overwrite` says.
                    guard lock.withLock({ rename(temporary.path, file.url.path) }) == 0 else {
                        throw SaveError(message: "cannot replace \(file.url.path): \(String(cString: strerror(errno)))",
                                        kind: .destination)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    throw error
                }
            }
            let sidecar: (ext: String, text: String)? = switch settings.ocr.sidecar {
            case .off: nil
            case .txt: ("txt", TextSidecar.plain(slice))
            case .md: ("md", TextSidecar.markdown(slice))
            }
            if let sidecar {
                let url = file.url.deletingPathExtension().appendingPathExtension(sidecar.ext)
                let temporary = Self.temporary(for: url)
                do {
                    try Data(sidecar.text.utf8).write(to: temporary)
                } catch {
                    throw SaveError(message: "cannot write \(url.path): \(error.localizedDescription)", kind: .destination)
                }
                do throws(SaveError) {
                    lock.lock()
                    defer { lock.unlock() }
                    try move(temporary, to: url)
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    throw error
                }
                sidecars.append(url)
            }
        }
        return sidecars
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
    /// asks for them, so that a long TIFF never holds them all.
    private func writeImages(_ pages: [(url: URL, resolution: Int)], to url: URL, format: Settings.Format,
                             session: String?) throws(SaveError) {
        var loadFailure: SaveError?
        do {
            try encoder.write(pageCount: pages.count, to: url, format: format,
                              options: ImageFileOptions(jpegQuality: settings.output.jpegQuality,
                                                        tiffCompression: settings.output.tiffCompression, session: session)) {
                (index: Int) throws(EncodeError) -> RasterPage in
                do throws(SaveError) {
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
            // The pages encoded for the PDF path already; here a failure is
            // almost always the destination.
            throw SaveError(message: "\(url.deletingLastPathComponent().path): \(error.message)", kind: .destination)
        }
    }

    /// Moves a finished file into place: without overwriting unless
    /// `output.overwrite` is on.
    private func move(_ temporary: URL, to final: URL) throws(SaveError) {
        let result: Int32 = settings.output.overwrite
            ? rename(temporary.path, final.path)
            : renamex_np(temporary.path, final.path, UInt32(RENAME_EXCL))
        guard result == 0 else {
            let exists = errno == EEXIST
            throw SaveError(message: "cannot save \(final.path): \(exists ? "it exists" : String(cString: strerror(errno)))",
                            kind: exists ? .exists : .destination)
        }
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
