// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapImaging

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
