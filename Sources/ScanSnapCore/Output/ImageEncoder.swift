// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The image codecs, which come from the platform (ImageIO on macOS).
public protocol ImageEncoder: Sendable {
    /// A baseline JPEG of an RGB or gray page, quality 1 to 100.
    func jpeg(_ page: RasterPage, quality: Int) throws(EncodeError) -> Data

    /// Writes one JPEG or PNG page, or a multi-page TIFF, with the pages'
    /// resolution recorded in the file.
    func write(_ pages: [RasterPage], to url: URL, format: Settings.Format,
               options: ImageFileOptions) throws(EncodeError)

    /// The same for `pageCount` pages that `page` gives one at a time, in
    /// order, so that the caller need not hold them all.
    func write(pageCount: Int, to url: URL, format: Settings.Format, options: ImageFileOptions,
               page: (Int) throws(EncodeError) -> RasterPage) throws(EncodeError)

    /// The session name recorded in an image file this tool wrote
    /// (`ImageFileOptions.session`), or nil.
    func session(of url: URL) -> String?
}

extension ImageEncoder {
    public func session(of url: URL) -> String? { nil }

    /// Collects the pages and writes them with `write(_:to:format:options:)`:
    /// for encoders that cannot hold fewer.
    public func write(pageCount: Int, to url: URL, format: Settings.Format, options: ImageFileOptions,
                      page: (Int) throws(EncodeError) -> RasterPage) throws(EncodeError) {
        var pages: [RasterPage] = []
        for index in 0..<pageCount { pages.append(try page(index)) }
        try write(pages, to: url, format: format, options: options)
    }
}

/// The session name in an output file's metadata: how `--reprocess` finds
/// the raw pages of a file.
public enum OutputSession {
    /// The XMP value for image files: Dublin Core's `source`, with a prefix
    /// that says what it is.
    public static let xmpPrefix = "scansnap session "

    /// Reads the session name from a PDF or image file this tool wrote.
    public static func read(_ url: URL, encoder: any ImageEncoder) -> String? {
        let name = url.pathExtension.lowercased() == "pdf" ? PDFWriter.session(of: url) : encoder.session(of: url)
        guard let name, isValid(name) else { return nil }
        return name
    }

    /// A session name is a folder name: letters, digits, and "-", "_", ".".
    public static func isValid(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }
}

public struct ImageFileOptions: Sendable, Equatable {
    public var jpegQuality: Int
    public var tiffCompression: Settings.TIFFCompression
    /// The session name to record in the file's XMP metadata.
    public var session: String?
    /// Where the encoder keeps temporary files while it writes (the pages
    /// of a TIFF of several pages): the folder of the pages saved, so that
    /// they take space on the session's volume, never on the destination's.
    /// Nil means the system's temporary directory.
    public var scratchDirectory: URL?

    public init(jpegQuality: Int, tiffCompression: Settings.TIFFCompression, session: String? = nil,
                scratchDirectory: URL? = nil) {
        self.jpegQuality = jpegQuality
        self.tiffCompression = tiffCompression
        self.session = session
        self.scratchDirectory = scratchDirectory
    }
}

public struct EncodeError: Error, CustomStringConvertible, Sendable {
    public let message: String
    /// The failure was with the temporary files in
    /// `ImageFileOptions.scratchDirectory`, not at the destination.
    public var scratch = false

    public init(_ message: String, scratch: Bool = false) {
        self.message = message
        self.scratch = scratch
    }
    public var description: String { message }
}
