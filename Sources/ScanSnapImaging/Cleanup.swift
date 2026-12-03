// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Despeckle and edge cleanup (processing.md §10): on a black-and-white page,
// connected black components smaller than `image.despeckle` pixels are
// removed, and so are long thin components that hug the border (the shadow
// of the sheet's edge). On every page, what lies outside the sheet's edges
// within the `image.edge_fill` margin is filled with the paper: the backing
// and the edge's shadow go, print close to the edge stays.

import ScanSnapCore

public enum Cleanup {
    public struct Result: Sendable {
        /// Specks removed.
        public let specks: Int
        /// Border components removed.
        public let borders: Int
    }

    /// A border component lies within this distance of the edge, at 300
    /// dpi (3 mm) ...
    static let borderReachAt300 = 36
    /// ... is at most this thick across the edge (2 mm) ...
    static let borderThicknessAt300 = 24
    /// ... and at least this long along it (20 mm).
    static let borderLengthAt300 = 236

    /// Cleans `page`; `paper` is the color to fill the margin with (white
    /// when nil), and `onSheet` tells the output pixels that show the sheet,
    /// which stay (nil: the whole margin is filled).
    public static func clean(_ page: RasterPage, despeckle: Int, edgeFill: Length,
                             paper: (Double, Double, Double)? = nil,
                             onSheet: ((Int, Int) -> Bool)? = nil) -> (page: RasterPage, result: Result) {
        let margin = max(0, Int((edgeFill.inches * Double(page.resolution)).rounded()))
        var page = fillEdges(page, margin: margin, paper: paper, onSheet: onSheet)
        guard page.kind == .mono else { return (page, Result(specks: 0, borders: 0)) }
        let (cleaned, specks, borders) = removeComponents(page, minimum: despeckle)
        page = cleaned
        return (page, Result(specks: specks, borders: borders))
    }

    static func fillEdges(_ page: RasterPage, margin: Int, paper: (Double, Double, Double)?,
                          onSheet: ((Int, Int) -> Bool)? = nil) -> RasterPage {
        guard margin > 0 else { return page }
        let w = page.width, h = page.height
        var pixels = page.pixels
        func inMargin(_ x: Int, _ y: Int) -> Bool {
            (x < margin || y < margin || x >= w - margin || y >= h - margin) && !(onSheet?(x, y) ?? false)
        }
        switch page.kind {
        case .mono:
            let rowBytes = RasterPage.bytesPerRow(.mono, w)
            for y in 0..<h {
                for x in 0..<w where inMargin(x, y) { pixels[y * rowBytes + x / 8] |= 0x80 >> UInt8(x % 8) }
            }
        case .gray, .rgb:
            let c = paper ?? (255, 255, 255)
            let fill: [UInt8] = page.kind == .gray
                ? [UInt8(((c.0 + c.1 + c.2) / 3).rounded())]
                : [UInt8(c.0.rounded()), UInt8(c.1.rounded()), UInt8(c.2.rounded())]
            let n = fill.count
            for y in 0..<h {
                for x in 0..<w where inMargin(x, y) {
                    for k in 0..<n { pixels[(y * w + x) * n + k] = fill[k] }
                }
            }
        }
        return RasterPage(kind: page.kind, width: w, height: h, resolution: page.resolution, pixels: pixels)
    }

    /// Removes black components (8-connected) of fewer than `minimum`
    /// pixels, and long thin ones along the border.
    static func removeComponents(_ page: RasterPage, minimum: Int) -> (RasterPage, Int, Int) {
        let w = page.width, h = page.height
        let rowBytes = RasterPage.bytesPerRow(.mono, w)
        let scale = Double(page.resolution) / 300
        let reach = Int(Double(borderReachAt300) * scale), thickness = Int(Double(borderThicknessAt300) * scale)
        let length = Int(Double(borderLengthAt300) * scale)
        var black = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w { black[y * w + x] = page.pixels[y * rowBytes + x / 8] & (0x80 >> UInt8(x % 8)) == 0 }
        }
        var seen = [Bool](repeating: false, count: w * h)
        var stack: [Int] = [], component: [Int] = []
        var pixels = page.pixels
        var specks = 0, borders = 0
        for start in 0..<(w * h) where black[start] && !seen[start] {
            component.removeAll(keepingCapacity: true)
            stack.append(start)
            seen[start] = true
            var minX = w, maxX = 0, minY = h, maxY = 0
            while let i = stack.popLast() {
                component.append(i)
                let x = i % w, y = i / w
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let j = ny * w + nx
                        if black[j] && !seen[j] {
                            seen[j] = true
                            stack.append(j)
                        }
                    }
                }
            }
            let bw = maxX - minX + 1, bh = maxY - minY + 1
            let speck = component.count < minimum
            // Along the left or right edge: thin across, long down; along
            // the top or bottom: the other way round.
            let border = (minX < reach || maxX >= w - reach) && bw <= thickness && bh >= length
                || (minY < reach || maxY >= h - reach) && bh <= thickness && bw >= length
            guard speck || border else { continue }
            if speck { specks += 1 } else { borders += 1 }
            for i in component {
                let x = i % w, y = i / w
                pixels[y * rowBytes + x / 8] |= 0x80 >> UInt8(x % 8)
            }
        }
        return (RasterPage(kind: .mono, width: w, height: h, resolution: page.resolution, pixels: pixels), specks, borders)
    }
}
