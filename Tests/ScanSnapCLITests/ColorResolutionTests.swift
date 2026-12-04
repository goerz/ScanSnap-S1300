// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapMac

/// `output.color_resolution`.
@Suite struct ColorResolution {
    private func resolved(_ values: [String: TOMLValue]) throws -> Settings {
        try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: values), overrides: []).settings
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-colorres-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func gray(_ width: Int, _ height: Int, _ value: (Int, Int) -> UInt8) -> RasterPage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = value(x, y) } }
        return RasterPage(kind: .gray, width: width, height: height, resolution: 300, pixels: pixels)
    }

    /// A color page of about 2 x 1.5 inches at 300 dpi, a size that 200 dpi
    /// does not divide: smooth tones with some grain, as a photo has.
    private func colorPage() -> RasterPage {
        let (width, height) = (601, 451)
        var state: UInt32 = 12345
        var pixels = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                for c in 0..<3 {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    let grain = Double(state >> 24) / 255 * 24 - 12
                    let tone = 128 + 90 * sin(Double(x) / Double(37 + 11 * c)) * cos(Double(y) / 53)
                    pixels[(y * width + x) * 3 + c] = UInt8(max(0, min(255, tone + grain)))
                }
            }
        }
        return RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels)
    }

    /// A black-and-white page of the same size, with bars of text height.
    private func monoPage() -> RasterPage {
        gray(601, 451) { x, y in (y / 30) % 3 == 1 && (x / 50) % 4 != 3 ? 0 : 255 }.toMono(threshold: 128)
    }

    @Test func theSettingTakesScanOrAResolution() throws {
        #expect(try resolved([:]).output.colorResolution == nil)
        #expect(try settings(["--set", "output.color_resolution=200"]).settings.output.colorResolution == 200)
        #expect(try settings(["--set", "output.color_resolution=scan"]).settings.output.colorResolution == nil)
        for bad in ["250", "0", "auto", "\"200\"", "2.5", "true"] {
            #expect(throws: SettingsError.self, "\(bad)") {
                try Override.parseSet("output.color_resolution=\(bad)")
            }
        }
    }

    @Test func monoPagesAndHigherSettingsChangeNothing() throws {
        let page = colorPage()
        for value: TOMLValue in [.string("scan"), .integer(300), .integer(600)] {
            let saver = Saver(settings: try resolved(["output.color_resolution": value]), encoder: ImageIOEncoder())
            let stored = saver.stored(page)
            #expect(stored.width == page.width && stored.resolution == 300 && stored.pixels == page.pixels)
        }
        let saver = Saver(settings: try resolved(["output.color_resolution": .integer(200)]), encoder: ImageIOEncoder())
        let mono = monoPage()
        #expect(saver.stored(mono).resolution == 300 && saver.stored(mono).pixels == mono.pixels)
        #expect(saver.stored(page).resolution == 200 && saver.stored(page).width == 401)
        // A 150 dpi scan is already below 200.
        let low = RasterPage(kind: .gray, width: 4, height: 4, resolution: 150, pixels: Array(repeating: 9, count: 16))
        #expect(saver.stored(low).resolution == 150)
    }

    @Test func grayPagesKeepTheirLevels() throws {
        let saver = Saver(settings: try resolved(["output.color_resolution": .integer(200), "image.depth": .integer(2)]),
                          encoder: ImageIOEncoder())
        let ramp = gray(300, 30) { x, _ in UInt8(x * 255 / 299) }.quantized(bits: 2)
        let stored = saver.stored(ramp)
        #expect(stored.width == 200)
        #expect(Set(stored.pixels).isSubset(of: [0, 85, 170, 255]))
    }

    /// The pixel size of each page's image in a PDF.
    private func imageSizes(_ url: URL) throws -> [CGSize] {
        let document = try #require(CGPDFDocument(url as CFURL))
        return try (1...document.numberOfPages).map { number in
            let page = try #require(document.page(at: number)?.dictionary)
            var resources: CGPDFDictionaryRef?, xobjects: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
            CGPDFDictionaryGetDictionary(page, "Resources", &resources)
            if let resources { CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects) }
            if let xobjects { CGPDFDictionaryGetStream(xobjects, "Im0", &stream) }
            let image = try #require(stream.flatMap(CGPDFStreamGetDictionary))
            var width: CGPDFInteger = 0, height: CGPDFInteger = 0
            #expect(CGPDFDictionaryGetInteger(image, "Width", &width) && CGPDFDictionaryGetInteger(image, "Height", &height))
            return CGSize(width: width, height: height)
        }
    }

    private func text(_ word: String) -> PageText {
        let box = TextQuad(x: 75, y: 120, width: 210, height: 45)
        return PageText(width: 601, height: 451, resolution: 300, source: "test", lines: [
            TextLine(text: word, confidence: 1, box: box, words: [TextWord(text: word, box: box)]),
        ])
    }

    /// Saves the mono and the color page as one PDF with a word on each.
    private func mixedPDF(_ colorResolution: TOMLValue, in directory: URL) throws -> URL {
        let mono = directory.appending(path: "mono.pbm"), color = directory.appending(path: "color.ppm")
        try ProcessingQueue.writePPM(monoPage(), to: mono)
        try ProcessingQueue.writePPM(colorPage(), to: color)
        let pages = [(url: mono, resolution: 300), (url: color, resolution: 300)]
        let saver = Saver(settings: try resolved(["output.color_resolution": colorResolution]), encoder: ImageIOEncoder())
        let plan = OutputPlan(directory: directory, stem: "doc-\(colorResolution.tomlLiteral)", format: .pdf,
                              pageCount: 2, split: 0, counterDigits: 3)
        _ = try saver.save(pages, plan: plan, metadata: nil)
        _ = try saver.addText([text("Mono"), text("Color")], pages: pages, plan: plan, metadata: nil)
        return plan.files[0].url
    }

    @Test func aMixedDocumentKeepsItsMonoPageAndItsLayout() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reduced = try mixedPDF(.integer(200), in: directory)
        let full = try mixedPDF(.string("scan"), in: directory)
        #expect(try imageSizes(full) == [CGSize(width: 601, height: 451), CGSize(width: 601, height: 451)])
        #expect(try imageSizes(reduced) == [CGSize(width: 601, height: 451), CGSize(width: 401, height: 301)])
        let reducedDocument = try #require(PDFDocument(url: reduced)), fullDocument = try #require(PDFDocument(url: full))
        for (index, word) in ["Mono", "Color"].enumerated() {
            let page = try #require(reducedDocument.page(at: index)), fullPage = try #require(fullDocument.page(at: index))
            // 601 x 451 px at 300 dpi, although 401 x 301 px at 200 dpi
            // would be a little larger.
            let mediaBox = page.bounds(for: .mediaBox)
            #expect(abs(mediaBox.width - 144.24) < 1e-3 && abs(mediaBox.height - 108.24) < 1e-3)
            #expect(page.bounds(for: .mediaBox) == fullPage.bounds(for: .mediaBox))
            let hit = try #require(reducedDocument.findString(word, withOptions: []).first)
            let fullHit = try #require(fullDocument.findString(word, withOptions: []).first)
            let box = hit.bounds(for: page), fullBox = fullHit.bounds(for: fullPage)
            #expect(abs(box.minX - fullBox.minX) < 1e-3 && abs(box.maxX - fullBox.maxX) < 1e-3, "\(word)")
            #expect(abs(box.minY - fullBox.minY) < 1e-3 && abs(box.maxY - fullBox.maxY) < 1e-3, "\(word)")
            // On the word's box: 75 px = 18 pt from the left.
            #expect(abs(box.minX - 18) < 0.5, "\(word)")
        }
        // The color page's JPEG is what shrinks.
        let reducedSize = try Data(contentsOf: reduced).count, fullSize = try Data(contentsOf: full).count
        #expect(Double(reducedSize) < 0.7 * Double(fullSize))
    }

    @Test func imageFilesRecordTheirResolution() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mono = directory.appending(path: "mono.pbm"), color = directory.appending(path: "color.ppm")
        try ProcessingQueue.writePPM(monoPage(), to: mono)
        try ProcessingQueue.writePPM(colorPage(), to: color)
        let saver = Saver(settings: try resolved(["output.color_resolution": .integer(150)]), encoder: ImageIOEncoder())
        let plan = OutputPlan(directory: directory, stem: "doc", format: .tiff, pageCount: 2, split: 0, counterDigits: 3)
        let file = try saver.save([(mono, 300), (color, 300)], plan: plan, metadata: nil)[0]
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let pages = try (0..<2).map { index in
            try #require(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
        }
        #expect(pages.map { $0[kCGImagePropertyPixelWidth] as? Int } == [601, 301])
        #expect(pages.map { $0[kCGImagePropertyDPIWidth] as? Double } == [300, 150])
    }
}
