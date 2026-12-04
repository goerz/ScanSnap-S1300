// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import ScanSnapCore

/// A fixed `page.size`: the finished page placed in the middle of a white
/// page of that size, or cut to it around its middle where it is larger.
/// It is the last step, so that nothing about the page's content differs
/// from what "auto" gives.
public enum PageCanvas {
    /// The canvas for a page of `width` x `height` pixels: the size as
    /// written (names are upright), turned only when the page fits that way
    /// and not as written. Within `tolerance` the page counts as fitting,
    /// and comes out at exactly the size.
    public static func size(_ size: PaperSize, width: Int, height: Int, resolution: Int, tolerance: Length)
        -> (width: Int, height: Int, turned: Bool) {
        let perMM = Double(resolution) / 25.4
        let w = Int((size.width.millimeters * perMM).rounded())
        let h = Int((size.height.millimeters * perMM).rounded())
        let slack = Int((tolerance.millimeters * perMM).rounded())
        func fits(_ a: Int, _ b: Int) -> Bool { width <= a + slack && height <= b + slack }
        if !fits(w, h), fits(h, w) { return (h, w, true) }
        return (w, h, false)
    }

    /// `page` in the middle of a white page of `width` x `height`, cut
    /// around its middle along a side where it is larger. Both sides of a
    /// sheet have the same size, so they are placed alike.
    public static func place(_ page: RasterPage, width: Int, height: Int) -> RasterPage {
        if page.width == width, page.height == height { return page }
        // The offset of the page within the canvas (negative: cut).
        let dx = (width - page.width) / 2, dy = (height - page.height) / 2
        let rowBytes = RasterPage.bytesPerRow(page.kind, width)
        switch page.kind {
        case .rgb, .gray:
            let c = page.components
            var pixels = [UInt8](repeating: 255, count: rowBytes * height)
            let x0 = max(0, dx), x1 = min(width, dx + page.width)
            guard x1 > x0 else { return RasterPage(kind: page.kind, width: width, height: height, resolution: page.resolution, pixels: pixels) }
            for y in max(0, dy)..<min(height, dy + page.height) {
                let source = (y - dy) * page.bytesPerRow + (x0 - dx) * c
                pixels.replaceSubrange((y * rowBytes + x0 * c)..<(y * rowBytes + x1 * c),
                                       with: page.pixels[source..<(source + (x1 - x0) * c)])
            }
            return RasterPage(kind: page.kind, width: width, height: height, resolution: page.resolution, pixels: pixels)
        case .mono:
            // 1 is white.
            var pixels = [UInt8](repeating: 0xFF, count: rowBytes * height)
            for y in max(0, dy)..<min(height, dy + page.height) {
                let row = (y - dy) * page.bytesPerRow
                for x in max(0, dx)..<min(width, dx + page.width) {
                    let sx = x - dx
                    if page.pixels[row + sx / 8] & (0x80 >> UInt8(sx % 8)) == 0 {
                        pixels[y * rowBytes + x / 8] &= ~(0x80 >> UInt8(x % 8))
                    }
                }
            }
            return RasterPage(kind: page.kind, width: width, height: height, resolution: page.resolution, pixels: pixels)
        }
    }
}
