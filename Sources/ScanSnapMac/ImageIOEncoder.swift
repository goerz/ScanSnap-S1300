// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import ScanSnapCore
import UniformTypeIdentifiers

/// JPEG, PNG, and TIFF through ImageIO.
public struct ImageIOEncoder: ImageEncoder {
    public init() {}

    public func jpeg(_ page: RasterPage, quality: Int) throws(EncodeError) -> Data {
        guard page.kind != .mono else { throw EncodeError("JPEG cannot hold a 1-bit page") }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw EncodeError("ImageIO has no JPEG encoder")
        }
        // Device color in the PDF: no profile in the JPEG.
        CGImageDestinationAddImage(destination, try image(page, tagged: false), [
            kCGImageDestinationLossyCompressionQuality: Double(quality) / 100,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw EncodeError("JPEG encoding failed") }
        return data as Data
    }

    public func write(_ pages: [RasterPage], to url: URL, format: Settings.Format,
                      options: ImageFileOptions) throws(EncodeError) {
        let type: UTType = switch format {
        case .jpeg: .jpeg
        case .png: .png
        case .tiff: .tiff
        case .pdf: throw EncodeError("PDF is not an ImageIO format here")
        }
        guard format == .tiff || pages.count == 1 else { throw EncodeError("\(format.rawValue) holds one page") }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, pages.count, nil) else {
            throw EncodeError("cannot create \(url.path)")
        }
        for page in pages {
            if format == .jpeg && page.kind == .mono { throw EncodeError("JPEG cannot hold a 1-bit page") }
            var properties: [CFString: Any] = [
                kCGImagePropertyDPIWidth: page.resolution,
                kCGImagePropertyDPIHeight: page.resolution,
            ]
            switch format {
            case .jpeg:
                properties[kCGImageDestinationLossyCompressionQuality] = Double(options.jpegQuality) / 100
            case .tiff:
                properties[kCGImagePropertyTIFFDictionary] = [
                    kCGImagePropertyTIFFCompression: Self.tiffCompression(options.tiffCompression, page: page),
                ]
            default:
                break
            }
            let cgImage = try image(page, tagged: true)
            if let session = options.session {
                // The session name as XMP dc:source, in every page.
                let metadata = CGImageMetadataCreateMutable()
                CGImageMetadataSetValueWithPath(metadata, nil, "dc:source" as CFString,
                                                (OutputSession.xmpPrefix + session) as CFString)
                CGImageDestinationAddImageAndMetadata(destination, cgImage, metadata, properties as CFDictionary)
            } else {
                CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(destination) else { throw EncodeError("writing \(url.path) failed") }
    }

    public func session(of url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let value = CGImageMetadataCopyStringValueWithPath(metadata, nil, "dc:source" as CFString) as String?,
              value.hasPrefix(OutputSession.xmpPrefix)
        else { return nil }
        return String(value.dropFirst(OutputSession.xmpPrefix.count))
    }

    /// The TIFF compression code. ImageIO writes 1-bit pages as Group 4
    /// whatever is asked, so mono pages are Group 4; gray and color pages
    /// get what `output.tiff.compression` says, which ImageIO honors for
    /// all four values (checked by reading the tag back from the file).
    static func tiffCompression(_ compression: Settings.TIFFCompression, page: RasterPage) -> Int {
        if page.kind == .mono { return 4 }
        return switch compression {
        case .none: 1
        case .lzw: 5
        case .jpeg: 7
        case .zip: 8
        }
    }

    /// A CGImage over the page's pixels. Files are tagged sRGB (or gray
    /// gamma 2.2), the PDF gets device color.
    func image(_ page: RasterPage, tagged: Bool) throws(EncodeError) -> CGImage {
        let space: CGColorSpace = switch (page.kind, tagged) {
        case (.rgb, true): CGColorSpace(name: CGColorSpace.sRGB)!
        case (.rgb, false): CGColorSpaceCreateDeviceRGB()
        case (_, true): CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
        case (_, false): CGColorSpaceCreateDeviceGray()
        }
        guard let provider = CGDataProvider(data: Data(page.pixels) as CFData),
              let image = CGImage(
                width: page.width, height: page.height,
                bitsPerComponent: page.bitsPerComponent, bitsPerPixel: page.bitsPerComponent * page.components,
                bytesPerRow: page.bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw EncodeError("cannot make an image of \(page.width) x \(page.height) \(page.kind.rawValue) pixels") }
        return image
    }
}
