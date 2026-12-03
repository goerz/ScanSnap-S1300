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
            kCGImageDestinationLossyCompressionQuality: Self.compressionQuality(quality),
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
                properties[kCGImageDestinationLossyCompressionQuality] = Self.compressionQuality(options.jpegQuality)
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

    /// ImageIO's compression quality for a `quality` on the standard JPEG
    /// scale (the IJG tables, scaled as libjpeg does), at which ImageIO
    /// writes the luminance table nearest the standard one. ImageIO's own
    /// scale runs much higher: 0.8 gives the tables of standard quality 94.
    /// Measured once with macOS 27 by encoding a ladder of values in steps
    /// of 0.0025 and reading back the tables; ImageIO's lowest tables are
    /// those of standard quality 22, so the qualities below share them.
    /// Below 1.0 ImageIO subsamples the chroma 2 x 2 (4:2:0).
    static func compressionQuality(_ quality: Int) -> Double {
        imageIOQuality[min(100, max(1, quality)) - 1]
    }

    static let imageIOQuality: [Double] = [
        0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000,
        0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000, 0.0000,
        0.0000, 0.0000, 0.0000, 0.0975, 0.1300, 0.1525, 0.1700, 0.1850, 0.1975, 0.2075,
        0.2175, 0.2275, 0.2350, 0.2425, 0.2500, 0.2575, 0.2625, 0.2700, 0.2775, 0.2800,
        0.2875, 0.2925, 0.2975, 0.3025, 0.3075, 0.3125, 0.3175, 0.3200, 0.3250, 0.3300,
        0.3325, 0.3375, 0.3425, 0.3450, 0.3500, 0.3550, 0.3600, 0.3650, 0.3700, 0.3750,
        0.3800, 0.3850, 0.3900, 0.3950, 0.4000, 0.4050, 0.4125, 0.4175, 0.4225, 0.4325,
        0.4400, 0.4450, 0.4500, 0.4600, 0.4675, 0.4750, 0.4850, 0.4950, 0.5025, 0.5125,
        0.5250, 0.5375, 0.5500, 0.5625, 0.5775, 0.5900, 0.6050, 0.6250, 0.6475, 0.6725,
        0.7000, 0.7300, 0.7625, 0.8075, 0.8550, 0.9200, 0.9900, 0.9950, 0.9950, 0.9950,
    ]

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
