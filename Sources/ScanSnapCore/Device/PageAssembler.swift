// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// A side of the sheet. The front head reads the side facing down in the
/// chute, which is the one the manual calls the front.
public enum Side: String, Sendable, CaseIterable {
    case front, back

    /// The sensor in the raw line: 0 for the front head, 1 for the back.
    public var sensor: Int { self == .front ? 0 : 1 }
}

/// An 8-bit RGB image whose memory is reserved up front, so that rows can be
/// written while the sheet is moving without the buffer ever growing.
/// Pages are untouched until written, so reserving the longest page costs
/// address space, not memory.
public final class PageBuffer: @unchecked Sendable {
    public let width: Int
    public let capacity: Int
    public internal(set) var height = 0
    let pixels: UnsafeMutablePointer<UInt8>

    public init(width: Int, capacity: Int) {
        self.width = width
        self.capacity = capacity
        pixels = calloc(max(1, width * 3 * capacity), 1)!.assumingMemoryBound(to: UInt8.self)
    }

    deinit { free(pixels) }

    public var rowBytes: Int { width * 3 }

    func row(_ y: Int) -> UnsafeMutablePointer<UInt8> { pixels + y * rowBytes }

    /// The rows written so far, top to bottom, RGB.
    public func withPixels<T>(_ body: (UnsafeBufferPointer<UInt8>) throws -> T) rethrows -> T {
        try body(UnsafeBufferPointer(start: pixels, count: rowBytes * height))
    }

    public func pixel(x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
        let p = row(y) + 3 * x
        return (p[0], p[1], p[2])
    }
}

/// Turns raw blocks into pages, off the thread that reads them: unpacks each
/// line, applies the flat-field, puts the channels in RGB order, mirrors the
/// back side (its head sees the sheet from the other side), and writes the
/// row into the page. Every line is kept, including the backing before and
/// after the sheet, so the page bounds come from the image.
public final class PageAssembler: @unchecked Sendable {
    public let layout: LineLayout
    public let sides: [Side]
    private let inputLinesPerInch: Int
    private let outputLinesPerInch: Int
    private let flatField: FlatField
    private let pages: [Side: PageBuffer]
    private var lastRow: [Side: Int] = [:]
    private var scratch: [UInt8]
    private let queue = DispatchQueue(label: "scansnap.assembly", qos: .userInitiated)

    public init(mode: ScanMode, resolution: Int, sides: [Side], flatField: FlatField) {
        layout = LineLayout.scan(mode, resolution: resolution)
        self.sides = sides
        inputLinesPerInch = mode.yResolution
        outputLinesPerInch = resolution
        self.flatField = flatField
        let capacity = mode.maxHeight * resolution / mode.yResolution
        var pages: [Side: PageBuffer] = [:]
        for side in sides {
            pages[side] = PageBuffer(width: layout.outputWidth, capacity: capacity)
            lastRow[side] = -1
        }
        self.pages = pages
        scratch = [UInt8](repeating: 0, count: layout.outputWidth * 3)
    }

    /// Queues one block of raw lines, the first of which is line `firstLine`
    /// of the scan.
    public func consume(_ block: [UInt8], firstLine: Int, lines: Int) {
        queue.async { self.assemble(block, firstLine: firstLine, lines: lines) }
    }

    /// Waits for the queued blocks and returns the pages.
    public func finish() -> [(Side, PageBuffer)] {
        queue.sync {}
        return sides.map { ($0, pages[$0]!) }
    }

    private func assemble(_ block: [UInt8], firstLine: Int, lines: Int) {
        let width = layout.outputWidth
        block.withUnsafeBufferPointer { raw in
            scratch.withUnsafeMutableBufferPointer { line in
                let unpacked = line.baseAddress!
                for i in 0..<lines {
                    let y = (firstLine + i) * outputLinesPerInch / inputLinesPerInch
                    for side in sides {
                        let page = pages[side]!
                        guard y > lastRow[side]!, y < page.capacity else { continue }
                        lastRow[side] = y
                        Descrambler.unpack(raw, lineStart: i * layout.lineStride, sensor: side.sensor,
                                           layout: layout, into: unpacked)
                        let gains = flatField.gains[side.sensor]
                        let destination = page.row(y)
                        let mirrored = side == .back
                        gains.withUnsafeBufferPointer { g in
                            for x in 0..<width {
                                let b = Self.corrected(unpacked[3 * x], g[3 * x])
                                let r = Self.corrected(unpacked[3 * x + 1], g[3 * x + 1])
                                let gr = Self.corrected(unpacked[3 * x + 2], g[3 * x + 2])
                                let d = destination + 3 * (mirrored ? width - 1 - x : x)
                                d[0] = r
                                d[1] = gr
                                d[2] = b
                            }
                        }
                        page.height = y + 1
                    }
                }
            }
        }
    }

    @inline(__always)
    static func corrected(_ value: UInt8, _ gain: Float) -> UInt8 {
        let v = Float(value) * gain + 0.5
        return v >= 255 ? 255 : UInt8(v)
    }
}
