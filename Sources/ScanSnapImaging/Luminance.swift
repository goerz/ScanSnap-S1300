// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import ScanSnapCore

/// The mean of the channels, read from a gray or color page.
struct Luminance {
    let width: Int
    let height: Int
    private let pixels: [UInt8]
    private let components: Int
    private let bytesPerRow: Int

    init(_ page: RasterPage) {
        precondition(page.kind != .mono, "sheet detection needs gray or color pixels")
        width = page.width
        height = page.height
        pixels = page.pixels
        components = page.components
        bytesPerRow = page.bytesPerRow
    }

    subscript(x: Int, y: Int) -> Double {
        let i = y * bytesPerRow + x * components
        if components == 1 { return Double(pixels[i]) }
        return (Double(pixels[i]) + Double(pixels[i + 1]) + Double(pixels[i + 2])) / 3
    }

    /// The sum of the channels: the luminance times `channels`, in
    /// integers.
    func sum(_ x: Int, _ y: Int) -> UInt16 {
        let i = y * bytesPerRow + x * components
        if components == 1 { return UInt16(pixels[i]) }
        return UInt16(pixels[i]) + UInt16(pixels[i + 1]) + UInt16(pixels[i + 2])
    }

    /// The number of channels averaged.
    var channels: Double { components == 1 ? 1 : 3 }
}
