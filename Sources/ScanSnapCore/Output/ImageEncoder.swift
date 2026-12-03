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
}

public struct ImageFileOptions: Sendable, Equatable {
    public var jpegQuality: Int
    public var tiffCompression: Settings.TIFFCompression

    public init(jpegQuality: Int, tiffCompression: Settings.TIFFCompression) {
        self.jpegQuality = jpegQuality
        self.tiffCompression = tiffCompression
    }
}

public struct EncodeError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}
