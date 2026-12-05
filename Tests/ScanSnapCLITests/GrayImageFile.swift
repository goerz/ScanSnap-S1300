// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import ScanSnapCore

/// Reads image files as gray pages, for the tests on the math fixture.
enum GrayImageFile {
    /// An image file drawn as an 8-bit gray page, or nil when it cannot be
    /// read.
    static func read(_ url: URL, resolution: Int = 300) -> RasterPage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 255, count: w * h)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? RasterPage(kind: .gray, width: w, height: h, resolution: resolution, pixels: pixels) : nil
    }
}
