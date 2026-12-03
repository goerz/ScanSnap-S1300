// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ScanSnapCore

/// A 1-bit page from a predicate that says which pixels are black.
private func page(width: Int, height: Int, black: (Int, Int) -> Bool) -> RasterPage {
    let rowBytes = (width + 7) / 8
    var bits = [UInt8](repeating: 0, count: rowBytes * height)
    for y in 0..<height {
        for x in 0..<width where !black(x, y) {
            bits[y * rowBytes + x / 8] |= 0x80 >> UInt8(x % 8)
        }
    }
    return RasterPage(kind: .mono, width: width, height: height, resolution: 72, pixels: bits)
}

/// Whether each pixel is black, row by row.
private func blackPixels(_ page: RasterPage) -> [Bool] {
    var result: [Bool] = []
    for y in 0..<page.height {
        for x in 0..<page.width {
            result.append(page.pixels[y * page.bytesPerRow + x / 8] & (0x80 >> UInt8(x % 8)) == 0)
        }
    }
    return result
}

/// Decodes Group 4 data with ImageIO, wrapped in a one-strip TIFF.
private func decodeWithImageIO(_ data: [UInt8], width: Int, height: Int) throws -> [Bool] {
    var tiff: [UInt8] = [0x49, 0x49, 42, 0, 8, 0, 0, 0]
    let entries: [(UInt16, UInt16, UInt32)] = [
        (256, 4, UInt32(width)), (257, 4, UInt32(height)), (258, 3, 1), (259, 3, 4), (262, 3, 0),
        (273, 4, 0), // strip offset, filled in below
        (277, 3, 1), (278, 4, UInt32(height)), (279, 4, UInt32(data.count)), (293, 4, 0),
    ]
    func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8)] }
    func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(v >> (8 * $0) & 0xff) } }
    let dataOffset = UInt32(8 + 2 + entries.count * 12 + 4)
    tiff += le16(UInt16(entries.count))
    for (tag, type, value) in entries {
        tiff += le16(tag) + le16(type) + le32(1)
        let v = tag == 273 ? dataOffset : value
        tiff += type == 3 ? le16(UInt16(v)) + [0, 0] : le32(v)
    }
    tiff += le32(0) + data
    let source = try #require(CGImageSourceCreateWithData(Data(tiff) as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let gray = UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: width * height)
    return gray.map { $0 < 128 }
}

/// Decodes the image of a one-page PDF with poppler's own CCITT decoder
/// (`pdfimages`), which reads the stream and its /DecodeParms as the PDF
/// stores them. A rendered page (`pdftoppm`) resamples and halftones the
/// image, so it cannot be compared pixel for pixel.
private func decodeWithPoppler(_ page: RasterPage, data: [UInt8]) throws -> [Bool] {
    let dir = FileManager.default.temporaryDirectory.appending(path: "scansnap-g4-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let pdf = dir.appending(path: "p.pdf")
    let writer = try PDFWriter(url: pdf)
    try writer.addPage(PDFImage(width: page.width, height: page.height, gray: true, bitsPerComponent: 1,
                                filter: .ccittG4, data: Data(data)),
                       widthPoints: page.widthPoints, heightPoints: page.heightPoints)
    try writer.finish(metadata: nil)
    let process = Process()
    process.executableURL = URL(filePath: pdfimages)
    process.arguments = [pdf.path, dir.appending(path: "img").path]
    try process.run()
    process.waitUntilExit()
    let pbm = try Data(contentsOf: dir.appending(path: "img-000.pbm"))
    // "P4\n<w> <h>\n" then rows of bits, 1 = black.
    var newlines = 0
    var start = 0
    for (i, byte) in pbm.enumerated() where byte == 0x0a {
        newlines += 1
        if newlines == 2 { start = i + 1; break }
    }
    let rowBytes = (page.width + 7) / 8
    var result: [Bool] = []
    for y in 0..<page.height {
        for x in 0..<page.width {
            result.append(pbm[start + y * rowBytes + x / 8] & (0x80 >> UInt8(x % 8)) != 0)
        }
    }
    return result
}

private let pdfimages = "/opt/homebrew/bin/pdfimages"

/// A random generator with a fixed seed, so failures reproduce.
private struct LCG {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int(state >> 33) % bound
    }
}

private let samples: [(String, RasterPage)] = {
    var rng = LCG(state: 42)
    var runs: [[Bool]] = []
    // Rows of random runs, short and long, so all modes and many codes occur.
    for _ in 0..<60 {
        var row: [Bool] = []
        var black = rng.next(2) == 0
        while row.count < 700 {
            let length = rng.next(4) == 0 ? rng.next(300) : rng.next(9)
            row += [Bool](repeating: black, count: length)
            black.toggle()
        }
        runs.append(Array(row.prefix(700)))
    }
    return [
        ("all white", page(width: 2592, height: 40) { _, _ in false }),
        ("all black", page(width: 2592, height: 40) { _, _ in true }),
        ("width not a multiple of 8", page(width: 37, height: 23) { x, y in (x * 3 + y * 5) % 11 < 4 }),
        ("single-pixel vertical lines", page(width: 301, height: 50) { x, _ in x % 7 == 3 }),
        ("checkerboard", page(width: 255, height: 64) { x, y in (x + y) % 2 == 0 }),
        ("random runs", page(width: 700, height: 60) { x, y in runs[y][x] }),
        // Every run length up to 2600 in both colors, in horizontal mode.
        ("every run length", page(width: 5300, height: 2600) { x, y in
            let split = y + 1
            return y % 2 == 0 ? x >= split && x < 2 * split + 3 : x < split
        }),
    ]
}()

@Suite struct GroupFourEncoding {
    @Test(arguments: samples.map(\.0))
    func decodesExactlyWithImageIO(_ name: String) throws {
        let page = try #require(samples.first { $0.0 == name }?.1)
        let data = Group4.encode(page)
        #expect(try decodeWithImageIO(data, width: page.width, height: page.height) == blackPixels(page))
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: pdfimages)), arguments: samples.map(\.0))
    func decodesExactlyWithPopplerFromAPDF(_ name: String) throws {
        let page = try #require(samples.first { $0.0 == name }?.1)
        #expect(try decodeWithPoppler(page, data: Group4.encode(page)) == blackPixels(page))
    }

    @Test func compressesPlainPagesAndGrowsOnACheckerboard() throws {
        let white = try #require(samples.first { $0.0 == "all white" }?.1)
        #expect(Group4.encode(white).count < 20)
        let checkerboard = try #require(samples.first { $0.0 == "checkerboard" }?.1)
        #expect(Group4.encode(checkerboard).count > checkerboard.pixels.count)
    }
}
