// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapImaging
import ScanSnapMac

/// A 100 dpi frame: a letter sheet on the backing, with a shadow, and a
/// dark bar on it unless `blank`.
private func frame(blank: Bool) -> RasterPage {
    let width = 900, height = 1250
    var pixels = [UInt8](repeating: 180, count: width * height)
    for y in 58..<1162 {
        for x in 23..<877 {
            let onSheet = y >= 60 && y < 1160 && x >= 25 && x < 875
            pixels[y * width + x] = onSheet ? 230 : 110
            if onSheet && !blank && y > 300 && y < 700 && x > 100 && x < 700 && y % 30 < 8 { pixels[y * width + x] = 40 }
        }
    }
    return RasterPage(kind: .gray, width: width, height: height, resolution: 100, pixels: pixels)
}

@Suite struct ProcessingInTheBackground {
    private func run(order: Settings.DuplexOrder) async throws -> [(Int, Side)] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "scansnap-processing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var page = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings.page
        page.rotate = .degrees(0)
        page.rotateBack = .degrees(0)
        let queue = ProcessingQueue(processor: PageProcessor(page: page, calibration: .none, orientation: nil), folder: folder,
                                    console: Console(level: .quiet, sink: Capture()))
        for sheet in 1...2 {
            var pages: [(side: Side, file: URL, resolution: Int)] = []
            for side in [Side.front, .back] {
                let file = folder.appending(path: SessionFolder.fileName(sheet: sheet, side: side))
                try ProcessingQueue.writePPM(frame(blank: sheet == 1 && side == .back), to: file)
                pages.append((side, file, 100))
            }
            queue.submit(sheet: sheet, pages: pages)
        }
        let entries = await queue.finish(order: order, blank: .drop, sides: .duplex)
        for entry in entries {
            let processed = try RasterPage.readPPM(entry.file, resolution: 100)
            #expect(processed.width == 850 && processed.height == 1100)
        }
        let record = try String(contentsOf: folder.appending(path: "processing.toml"), encoding: .utf8)
        #expect(record.contains("snapped = \"letter\""))
        #expect(record.contains("blank = true"))
        return entries.map { ($0.sheet, $0.side) }
    }

    @Test func pagesComeInReadingOrderWithoutTheBlankOnes() async throws {
        let normal = try await run(order: .normal)
        #expect(normal.map(\.0) == [1, 2, 2] && normal.map(\.1) == [.front, .front, .back])
        let swapped = try await run(order: .swapped)
        #expect(swapped.map(\.0) == [1, 2, 2] && swapped.map(\.1) == [.front, .back, .front])
    }
}

/// A 100 dpi frame of `side` like `frame(blank:)`, with the backing before
/// the sheet on the front and after it on the back, and column `light`
/// scaled by `factor` over the whole frame, as a wrong gain from the
/// calibration leaves it.
private func frame(side: Side, light: Int, factor: Double) -> RasterPage {
    let width = 900, height = 1250
    let top = side == .front ? 120 : 0, bottom = top + 1100
    var pixels = [UInt8](repeating: 180, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            let onSheet = y >= top && y < bottom && x >= 25 && x < 875
            var v = onSheet ? 230.0 : 180
            if onSheet && y > top + 300 && y < top + 700 && x > 100 && x < 700 && y % 30 < 8 { v = 40 }
            if x == light { v *= factor }
            pixels[y * width + x] = UInt8(min(255, v.rounded()))
        }
    }
    return RasterPage(kind: .gray, width: width, height: height, resolution: 100, pixels: pixels)
}

@Suite struct LightColumnWarning {
    /// Columns read light by the calibration come back on every sheet of
    /// the batch: one that shows (8 percent) is a warning at the first
    /// sheet of each head, and a detail after it; one that does not (3
    /// percent) is a detail only.
    @Test func aVisibleLightColumnIsWarnedAboutOncePerHead() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "scansnap-light-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings
        var page = settings.page
        page.rotate = .degrees(0)
        page.rotateBack = .degrees(0)
        let capture = Capture()
        let queue = ProcessingQueue(processor: PageProcessor(page: page, calibration: .none, orientation: nil, image: settings.image),
                                    folder: folder, console: Console(level: .verbose, sink: capture, isTerminal: false))
        for sheet in 1...2 {
            var pages: [(side: Side, file: URL, resolution: Int)] = []
            for (side, light, factor) in [(Side.front, 400, 1.08), (.back, 300, 1.03)] {
                let file = folder.appending(path: SessionFolder.fileName(sheet: sheet, side: side))
                try ProcessingQueue.writePPM(frame(side: side, light: light, factor: factor), to: file)
                pages.append((side, file, 100))
            }
            queue.submit(sheet: sheet, pages: pages)
        }
        _ = await queue.finish(order: .normal, blank: .keep, sides: .duplex)
        let lines = capture.text.split(separator: "\n")
        let front = lines.filter { $0.contains("column 400 reads 8 percent light") }
        let back = lines.filter { $0.contains("column 300 reads 3 percent light") }
        #expect(front.count == 2 && back.count == 2)
        #expect(front.filter { $0.hasPrefix("scansnap: warning: ") }.count == 1)
        #expect(back.allSatisfy { !$0.contains("warning") })
        #expect(lines.filter { $0.contains("streaks corrected by gain at column 400 (+8%)") }.count == 2)
    }
}

private func path(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false).trimmingCharacters(in: ["/"]) }

@Suite struct ReprocessFromAFile {
    @Test func imagesAndPDFsLeadBackToTheirSession() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-reprocess-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = root.appending(path: "2026-12-03-120000")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        try Data("[session]\n".utf8).write(to: session.appending(path: "session.toml"))
        let encoder = ImageIOEncoder()
        let page = RasterPage(kind: .gray, width: 4, height: 4, resolution: 300, pixels: [UInt8](repeating: 200, count: 16))
        for format in [Settings.Format.png, .jpeg, .tiff] {
            let file = root.appending(path: "page.\(format.rawValue)")
            try encoder.write([page], to: file, format: format,
                              options: ImageFileOptions(jpegQuality: 80, tiffCompression: .lzw, session: "2026-12-03-120000"))
            guard case let .file(found, folder) = try ScanSnapCommand.reprocessSource(file.path, root: root, encoder: encoder) else {
                Issue.record("\(format) did not lead to a file")
                continue
            }
            #expect(path(found) == path(file) && path(folder) == path(session), "\(format)")
        }
        let unmarked = root.appending(path: "unmarked.png")
        try encoder.write([page], to: unmarked, format: .png, options: ImageFileOptions(jpegQuality: 80, tiffCompression: .lzw))
        #expect(throws: ExitError.self) { try ScanSnapCommand.reprocessSource(unmarked.path, root: root, encoder: encoder) }
        let gone = root.appending(path: "gone.png")
        try encoder.write([page], to: gone, format: .png,
                          options: ImageFileOptions(jpegQuality: 80, tiffCompression: .lzw, session: "2026-01-01-000000"))
        #expect(throws: ExitError.self) { try ScanSnapCommand.reprocessSource(gone.path, root: root, encoder: encoder) }
        guard case let .folder(folder) = try ScanSnapCommand.reprocessSource("2026-12-03-120000", root: root, encoder: encoder) else {
            Issue.record("a session name did not lead to its folder")
            return
        }
        #expect(path(folder) == path(session))
    }
}

@Suite struct ProcessedPageFiles {
    @Test func blackAndWhitePagesRoundTripAsPBM() throws {
        let width = 21, height = 5
        let rowBytes = RasterPage.bytesPerRow(.mono, width)
        let bits = (0..<(rowBytes * height)).map { UInt8(truncatingIfNeeded: $0 &* 37) }
        let page = RasterPage(kind: .mono, width: width, height: height, resolution: 300, pixels: bits)
        let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-pbm-\(getpid()).pbm")
        defer { try? FileManager.default.removeItem(at: url) }
        try ProcessingQueue.writePPM(page, to: url)
        let data = try Data(contentsOf: url)
        #expect(data.starts(with: Data("P4\n21 5\n".utf8)))
        let back = try RasterPage.readPPM(url, resolution: 300)
        #expect(back.kind == .mono && back.width == width && back.height == height)
        #expect(back.pixels == bits)
    }
}
