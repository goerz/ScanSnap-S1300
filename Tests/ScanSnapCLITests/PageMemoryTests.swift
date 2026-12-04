// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// What keeps the memory of a long session from growing with its pages:
// the stages hold a page only while they work on it. The sizes and times
// themselves are measured by LongSessionTests (SCANSNAP_LONG=1).

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapImaging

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
