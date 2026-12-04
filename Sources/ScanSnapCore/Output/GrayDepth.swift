// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

/// `image.depth` below 8: gray pages with 16 (4 bits) or 4 (2 bits)
/// levels, stored packed where the format allows it.
extension RasterPage {
    /// A gray page rounded to the `bits`-bit levels, still one byte per
    /// pixel (0, 17, 34, ... 255 for 4 bits). Other pages are returned as
    /// they are.
    public func quantized(bits: Int) -> RasterPage {
        guard kind == .gray, (1...7).contains(bits) else { return self }
        let levels = (1 << bits) - 1
        let table = (0..<256).map { v -> UInt8 in
            let level = (Double(v) * Double(levels) / 255).rounded()
            return UInt8((level * 255 / Double(levels)).rounded())
        }
        return RasterPage(kind: kind, width: width, height: height, resolution: resolution,
                          pixels: pixels.map { table[Int($0)] })
    }

    /// The gray pixels packed `bits` to a sample, the first in the high
    /// bits, rows padded to whole bytes, as PDF, PNG, and TIFF store them.
    public func packedGray(bits: Int) -> (bytesPerRow: Int, data: [UInt8]) {
        precondition(kind == .gray && [1, 2, 4].contains(bits), "packs gray pages to 1, 2, or 4 bits")
        let levels = (1 << bits) - 1
        let perByte = 8 / bits
        let rowBytes = (width + perByte - 1) / perByte
        var data = [UInt8](repeating: 0, count: rowBytes * height)
        for y in 0..<height {
            for x in 0..<width {
                let level = Int((Double(pixels[y * width + x]) * Double(levels) / 255).rounded())
                let shift = 8 - bits * (x % perByte + 1)
                data[y * rowBytes + x / perByte] |= UInt8(level << shift)
            }
        }
        return (rowBytes, data)
    }
}
