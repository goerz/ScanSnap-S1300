// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ScanSnapCore
import Vision

/// Text recognition with Vision's accurate recognizer, on-device. Each line
/// comes with its words, and each word with its own box, from the
/// recognizer's box for that range of the line's text.
public struct VisionTextRecognizer: TextRecognizer {
    public init() {}

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    public func recognize(_ page: RasterPage, languages: [String]?) throws -> PageText {
        guard let image = Self.image(page) else { throw Failure(description: "cannot make an image of the page") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if let languages, !languages.isEmpty {
            request.recognitionLanguages = languages
        } else {
            request.automaticallyDetectsLanguage = true
        }
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            throw Failure(description: "Vision failed: \(error.localizedDescription)")
        }
        let w = Double(page.width), h = Double(page.height)
        // Vision's coordinates are shares of the image, origin at the bottom
        // left; the page's are pixels from the top left.
        func point(_ p: CGPoint) -> TextPoint { TextPoint(Double(p.x) * w, (1 - Double(p.y)) * h) }
        func quad(_ o: VNRectangleObservation) -> TextQuad {
            TextQuad(topLeft: point(o.topLeft), topRight: point(o.topRight),
                     bottomRight: point(o.bottomRight), bottomLeft: point(o.bottomLeft))
        }
        var lines: [TextLine] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
            var words: [TextWord] = []
            for word in text.split(whereSeparator: \.isWhitespace) {
                let range = word.startIndex..<word.endIndex
                guard let box = try? candidate.boundingBox(for: range) else { continue }
                words.append(TextWord(text: String(word), box: quad(box)))
            }
            lines.append(TextLine(text: words.map(\.text).joined(separator: " "), confidence: Double(candidate.confidence),
                                  box: quad(observation), words: words))
        }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let source = "Vision VNRecognizeTextRequest accurate, revision \(request.revision), "
            + "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return PageText(width: page.width, height: page.height, resolution: page.resolution, source: source, lines: lines)
    }

    /// A throwaway recognition on a small blank image.
    public func warmUp() {
        let page = RasterPage(kind: .gray, width: 256, height: 64, resolution: 300, pixels: [UInt8](repeating: 255, count: 256 * 64))
        _ = try? recognize(page, languages: nil)
    }

    static func image(_ page: RasterPage) -> CGImage? {
        var page = page
        if page.kind == .mono {
            // Vision takes 8-bit images: black 0, white 255.
            let rowBytes = RasterPage.bytesPerRow(.mono, page.width)
            var gray = [UInt8](repeating: 0, count: page.width * page.height)
            for y in 0..<page.height {
                for x in 0..<page.width where page.pixels[y * rowBytes + x / 8] & (0x80 >> UInt8(x % 8)) != 0 {
                    gray[y * page.width + x] = 255
                }
            }
            page = RasterPage(kind: .gray, width: page.width, height: page.height, resolution: page.resolution, pixels: gray)
        }
        guard let provider = CGDataProvider(data: Data(page.pixels) as CFData) else { return nil }
        let space = page.kind == .rgb ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
        return CGImage(width: page.width, height: page.height, bitsPerComponent: 8, bitsPerPixel: 8 * page.components,
                       bytesPerRow: page.bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
