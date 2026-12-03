// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore
import ScanSnapMac
import Testing

@Suite struct JPEGQuality {
    /// The IJG luminance table at `quality`, scaled as libjpeg does.
    static func standardTable(_ quality: Int) -> [Int] {
        let base = [16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55,
                    14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
                    18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
                    49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99]
        let scale = quality < 50 ? 5000 / quality : 200 - 2 * quality
        return base.map { min(255, max(1, ($0 * scale + 50) / 100)) }
    }

    /// The luminance quantization table (table 0) of a JPEG file.
    static func lumaTable(_ data: Data) -> [Int] {
        let b = [UInt8](data)
        var i = 2
        while i + 4 < b.count, b[i] == 0xFF {
            let marker = b[i + 1], length = Int(b[i + 2]) << 8 | Int(b[i + 3])
            if marker == 0xDB {
                var j = i + 4
                while j < i + 2 + length {
                    let precision = b[j] >> 4, id = b[j] & 15
                    j += 1
                    var table: [Int] = []
                    for _ in 0..<64 {
                        table.append(precision == 0 ? Int(b[j]) : Int(b[j]) << 8 | Int(b[j + 1]))
                        j += precision == 0 ? 1 : 2
                    }
                    if id == 0 { return table }
                }
            }
            if marker == 0xDA { break }
            i += 2 + length
        }
        return []
    }

    private func page() -> RasterPage {
        let w = 64, h = 64
        let pixels = (0..<(w * h * 3)).map { UInt8(($0 * 37) % 251) }
        return RasterPage(kind: .rgb, width: w, height: h, resolution: 300, pixels: pixels)
    }

    /// `quality` is on the standard scale: the default 80 gives tables
    /// within a few percent of the standard ones (ImageIO's own 0.8 would
    /// give those of 94, a third of the size). Compared as sums, which do
    /// not depend on the zigzag order.
    @Test(arguments: [50, 80, 90])
    func qualityIsOnTheStandardScale(quality: Int) throws {
        let data = try ImageIOEncoder().jpeg(page(), quality: quality)
        let sum = Double(Self.lumaTable(data).reduce(0, +))
        let standard = Double(Self.standardTable(quality).reduce(0, +))
        #expect(abs(sum - standard) <= 0.05 * standard)
    }
}
