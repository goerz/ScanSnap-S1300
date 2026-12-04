// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ImageIO
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
import ScanSnapMac

@Suite struct GrayDepth {
    /// A gray ramp, 300 x 40.
    private func ramp() -> RasterPage {
        let w = 300, h = 40
        return RasterPage(kind: .gray, width: w, height: h, resolution: 300,
                          pixels: (0..<(w * h)).map { UInt8(($0 % w) * 255 / (w - 1)) })
    }

    @Test func levelsAndPacking() {
        let page = ramp()
        #expect(Set(page.quantized(bits: 4).pixels).count == 16)
        #expect(Set(page.quantized(bits: 2).pixels) == [0, 85, 170, 255])
        let small = RasterPage(kind: .gray, width: 3, height: 2, resolution: 300, pixels: [0, 255, 85, 170, 255, 0])
        let packed = small.packedGray(bits: 2)
        #expect(packed.bytesPerRow == 1)
        #expect(packed.data == [0b00_11_01_00, 0b10_11_00_00])
        #expect(small.packedGray(bits: 4).data == [0x0f, 0x50, 0xaf, 0x00])
    }

    private func saved(_ format: Settings.Format, depth: Int) throws -> (URL, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "scansnap-depth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "page.pgm")
        try ProcessingQueue.writePPM(ramp().quantized(bits: depth), to: url)
        let settings = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: ["image.depth": .integer(Int64(depth))]),
                                                    overrides: []).settings
        let plan = OutputPlan(directory: dir, stem: "doc", format: format, pageCount: 1, split: 0, counterDigits: 3)
        let files = try Saver(settings: settings, encoder: ImageIOEncoder()).save([(url, 300)], plan: plan, metadata: nil)
        return (dir, files[0])
    }

    @Test func pdfStoresFourBitsWithFlate() throws {
        let (dir, file) = try saved(.pdf, depth: 4)
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(text.contains("/ColorSpace /DeviceGray /BitsPerComponent 4 /Filter /FlateDecode"))
    }

    /// ImageIO writes gray samples with 8 bits: PNG and TIFF keep the levels.
    @Test(arguments: [Settings.Format.png, .tiff])
    func imageFilesKeepTheLevels(format: Settings.Format) throws {
        let (dir, file) = try saved(format, depth: 2)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = try #require(image.dataProvider?.data as Data?)
        #expect(image.bitsPerComponent == 8 && image.width == 300)
        #expect(Set(data).count <= 4)
    }
}
