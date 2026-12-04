// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// What keeps the memory of a long session from growing with its pages:
// the stages hold a page only while they work on it. The sizes and times
// themselves are measured by LongSessionTests (SCANSNAP_LONG=1).

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapImaging
import ScanSnapMac

/// A 100 dpi frame of a letter sheet on the backing, with bars of "text".
private func frame() -> RasterPage {
    let width = 900, height = 1250
    var pixels = [UInt8](repeating: 180, count: width * height)
    for y in 58..<1162 {
        for x in 23..<877 {
            let onSheet = y >= 60 && y < 1160 && x >= 25 && x < 875
            pixels[y * width + x] = onSheet ? 230 : 110
            if onSheet && y > 300 && y < 700 && x > 100 && x < 700 && y % 30 < 8 { pixels[y * width + x] = 40 }
        }
    }
    return RasterPage(kind: .gray, width: width, height: height, resolution: 100, pixels: pixels)
}

/// Notes the first pixel of every page it is given.
private final class NotingRecognizer: TextRecognizer, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [UInt8] = []
    var firstPixels: [UInt8] { lock.withLock { seen } }

    func recognize(_ page: RasterPage, languages: [String]?) throws -> PageText {
        lock.withLock { seen.append(page.pixels[0]) }
        return PageText(width: page.width, height: page.height, resolution: page.resolution, source: "test", lines: [])
    }

    func warmUp() {}
}

@Suite struct PagesWaitingForRecognition {
    /// Recognition that falls behind the processing must not hold the
    /// pages it has yet to read: each is read from its processed file when
    /// its turn comes. Here recognition waits until every page is
    /// processed, and the files are then replaced: the recognizer sees the
    /// replacements.
    @Test func areReadFromTheirFilesWhenTheirTurnComes() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "scansnap-waiting-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings
        var page = settings.page
        page.rotate = .degrees(0)
        page.rotateBack = .degrees(0)
        let recognizer = NotingRecognizer()
        let queue = ProcessingQueue(processor: PageProcessor(page: page, calibration: .none, orientation: nil), folder: folder,
                                    console: Console(level: .quiet, sink: Capture()),
                                    recognition: .init(recognizer: recognizer, settings: settings.ocr))
        queue.textOperations.isSuspended = true
        for sheet in 1...3 {
            var pages: [(side: Side, file: URL, resolution: Int)] = []
            for side in [Side.front, .back] {
                let file = folder.appending(path: SessionFolder.fileName(sheet: sheet, side: side))
                try ProcessingQueue.writePPM(frame(), to: file)
                pages.append((side, file, 100))
            }
            queue.submit(sheet: sheet, pages: pages)
        }
        let entries = await queue.processed(order: .normal)
        #expect(entries.count == 6)
        for entry in entries {
            #expect(entry.file.deletingLastPathComponent().lastPathComponent == ProcessingQueue.folderName)
            let processed = try RasterPage.readPPM(entry.file, resolution: 100)
            try ProcessingQueue.writePPM(RasterPage(kind: .gray, width: processed.width, height: processed.height, resolution: 100,
                                                    pixels: [UInt8](repeating: 7, count: processed.width * processed.height)),
                                         to: entry.file)
        }
        queue.textOperations.isSuspended = false
        let texts = await queue.texts(for: entries)
        #expect(texts.count == 6 && texts.allSatisfy { $0 != nil })
        #expect(recognizer.firstPixels == [UInt8](repeating: 7, count: 6))
    }
}

/// Asks for each page just before it would encode it, after overwriting
/// that page's raw file with a page of `marker`: a saver that loaded the
/// pages before asking would hand over the earlier content.
private struct OverwritingEncoder: ImageEncoder {
    let files: [URL]
    let marker: UInt8
    let seen = NotedPixels()

    final class NotedPixels: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [UInt8] = []
        func note(_ value: UInt8) { lock.withLock { values.append(value) } }
        var all: [UInt8] { lock.withLock { values } }
    }

    func jpeg(_ page: RasterPage, quality: Int) throws(EncodeError) -> Data { Data() }

    func write(_ pages: [RasterPage], to url: URL, format: Settings.Format, options: ImageFileOptions) throws(EncodeError) {
        throw EncodeError("the saver must ask for the pages one at a time")
    }

    func write(pageCount: Int, to url: URL, format: Settings.Format, options: ImageFileOptions,
               page: (Int) throws(EncodeError) -> RasterPage) throws(EncodeError) {
        for index in 0..<pageCount {
            let replacement = RasterPage(kind: .gray, width: 8, height: 8, resolution: 300,
                                         pixels: [UInt8](repeating: marker, count: 64))
            do {
                try ProcessingQueue.writePPM(replacement, to: files[index])
            } catch {
                throw EncodeError("\(error)")
            }
            seen.note(try page(index).pixels[0])
        }
        FileManager.default.createFile(atPath: url.path, contents: Data("image".utf8))
    }
}

@Suite struct ImageFilesOfManyPages {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-pages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func theSaverLoadsEachPageWhenTheEncoderAsks() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = (1...3).map { directory.appending(path: "page-\($0).pgm") }
        for file in files {
            try ProcessingQueue.writePPM(RasterPage(kind: .gray, width: 8, height: 8, resolution: 300,
                                                    pixels: [UInt8](repeating: 200, count: 64)), to: file)
        }
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings
        let encoder = OverwritingEncoder(files: files, marker: 9)
        let plan = OutputPlan(directory: directory, stem: "doc", format: .tiff, pageCount: 3, split: 0, counterDigits: 3)
        _ = try Saver(settings: settings, encoder: encoder).save(files.map { ($0, 300) }, plan: plan, metadata: nil)
        #expect(encoder.seen.all == [9, 9, 9])
    }

    /// The pages of a TIFF wait in temporary files until ImageIO writes
    /// them: each comes back as it went in.
    @Test func aTIFFOfSeveralPagesKeepsEveryPage() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (width, height) = (301, 207)
        func pixels(_ count: Int, _ seed: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) } }
        let pages = [
            RasterPage(kind: .rgb, width: width, height: height, resolution: 300, pixels: pixels(width * height * 3, 1)),
            RasterPage(kind: .gray, width: width, height: height, resolution: 200, pixels: pixels(width * height, 2)),
            RasterPage(kind: .mono, width: width, height: height, resolution: 300,
                       pixels: pixels(RasterPage.bytesPerRow(.mono, width) * height, 3)),
        ]
        let file = directory.appending(path: "doc.tif")
        try ImageIOEncoder().write(pageCount: pages.count, to: file, format: .tiff,
                                   options: ImageFileOptions(jpegQuality: 90, tiffCompression: .lzw, session: "2026-12-04-100000")) {
            pages[$0]
        }
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 3)
        for (index, page) in pages.enumerated() {
            let image = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
            #expect(image.width == width && image.height == height)
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
            #expect(properties[kCGImagePropertyDPIWidth] as? Double == Double(page.resolution))
            let data = try #require(image.dataProvider?.data as Data?)
            let bytes = image.bitsPerPixel / 8
            switch page.kind {
            case .rgb:
                #expect(image.bitsPerComponent == 8)
                let row = 117
                let matches = (0..<width).allSatisfy { x in
                    (0..<3).allSatisfy { data[row * image.bytesPerRow + x * bytes + $0] == page.pixels[(row * width + x) * 3 + $0] }
                }
                #expect(matches)
            case .gray:
                let row = 61
                #expect((0..<width).allSatisfy { data[row * image.bytesPerRow + $0 * bytes] == page.pixels[row * width + $0] })
            case .mono:
                // ImageIO may give the bits back as 1-bit rows or as 8-bit gray.
                let row = 33
                let matches = (0..<width).allSatisfy { x in
                    let white = page.pixels[row * page.bytesPerRow + x / 8] & (0x80 >> UInt8(x % 8)) != 0
                    let value = image.bitsPerPixel == 1
                        ? data[row * image.bytesPerRow + x / 8] & (0x80 >> UInt8(x % 8)) != 0
                        : data[row * image.bytesPerRow + x * bytes] > 127
                    return value == white
                }
                #expect(matches)
            }
        }
        #expect(ImageIOEncoder().session(of: file) == "2026-12-04-100000")
    }
}
