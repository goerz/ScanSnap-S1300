// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Despeckle and edge cleanup (Docs/processing.md, "Cleanup"): on a
// black-and-white page, connected black components smaller than
// `image.despeckle` pixels are removed, and so are long thin components that
// hug the border (the shadow of the sheet's edge). On every page, within the
// `image.edge_fill` margin, what lies outside the sheet's traced edges is
// filled with the paper, and so is each region that differs from the paper
// (black on a binarized page, a color well off the paper's on the others)
// when it touches the edge and lies wholly inside the margin: the edge's
// shadow. A region that reaches further into the page is print (a picture or
// frame running to the edge) and stays whole, as does print near the edge
// that does not touch it.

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
    /// In the margin, a pixel differs from the paper beside it when it is
    /// darker than this share of the paper's luminance (a shadow) ...
    static let edgeDarker = 0.8
    /// ... or when its chroma (its color less its mean) is this share of
    /// the paper's luminance away from the paper's (the backing on blue or
    /// yellowed paper).
    static let edgeChroma = 0.1
    /// The paper beside the edge: per stretch of this many pixels along
    /// each side at 300 dpi, the median color of the lightest quarter of
    /// the pixels from half a margin to two margins in (print, such as a
    /// check's frame, fills much of that strip, the shadow only its outer
    /// part).
    static let edgeStretchAt300 = 64
    /// A region touches the edge when it comes this close to the page's
    /// border or to what lies outside the sheet, at 300 dpi.
    static let edgeTouchAt300 = 2
    /// The paint grows this many pixels into the shadow's soft rim (pixels
    /// darker than `rimLevel` of the paper next to a painted one).
    static let rimGrowth = 2
    static let rimLevel = 0.92

    /// Cleans `page`; `onSheet` tells the output pixels that show the sheet
    /// (nil: all of them). The margin is filled with the paper beside each
    /// stretch of edge, white on a black-and-white page.
    public static func clean(_ page: RasterPage, despeckle: Int, edgeFill: Length,
                             onSheet: ((Int, Int) -> Bool)? = nil) -> (page: RasterPage, result: Result) {
        let margin = max(0, Int((edgeFill.inches * Double(page.resolution)).rounded()))
        var page = fillEdges(page, margin: margin, onSheet: onSheet)
        guard page.kind == .mono else { return (page, Result(specks: 0, borders: 0)) }
        // `despeckle` counts pixels at 300 dpi; at other resolutions the
        // same area on paper, unrounded (6 is 1.5 pixels at 150 dpi).
        let scale = Double(page.resolution) / 300
        let (cleaned, specks, borders) = removeComponents(page, minimum: Double(despeckle) * scale * scale)
        page = cleaned
        return (page, Result(specks: specks, borders: borders))
    }

    static func fillEdges(_ page: RasterPage, margin: Int, onSheet: ((Int, Int) -> Bool)? = nil) -> RasterPage {
        let w = page.width, h = page.height
        guard margin > 0, w > 6 * margin, h > 6 * margin else { return page }
        var pixels = page.pixels
        let mono = page.kind == .mono
        let rowBytes = RasterPage.bytesPerRow(.mono, w)
        let n = mono ? 1 : page.components
        func depth(_ x: Int, _ y: Int) -> Int { min(x, y, w - 1 - x, h - 1 - y) }
        // Sides: 0 top, 1 bottom, 2 left, 3 right. For each, the distance
        // into the page and the position along the side, and back.
        func inward(_ side: Int, _ x: Int, _ y: Int) -> Int {
            switch side { case 0: y; case 1: h - 1 - y; case 2: x; default: w - 1 - x }
        }
        func along(_ side: Int, _ x: Int, _ y: Int) -> Int { side < 2 ? x : y }
        func index(_ side: Int, _ a: Int, _ d: Int) -> Int {
            switch side { case 0: d * w + a; case 1: (h - 1 - d) * w + a; case 2: a * w + d; default: a * w + (w - 1 - d) }
        }
        func length(_ side: Int) -> Int { side < 2 ? w : h }

        // What lies outside the sheet's traced edges, within three margins
        // of the border (a page snapped to a larger size has the sheet up to
        // 2 mm in), and per position along each side how far it reaches:
        // the margin counts from there, the sheet's edge.
        let deep = 3 * margin
        var outside = [Bool](repeating: false, count: w * h)
        var offset = (0..<4).map { [Int](repeating: 0, count: length($0)) }
        if let onSheet {
            for side in 0..<4 {
                for a in 0..<length(side) {
                    var d = 0
                    while d < deep {
                        let i = index(side, a, d)
                        guard !onSheet(i % w, i / w) else { break }
                        outside[i] = true
                        d += 1
                    }
                    offset[side][a] = d
                }
            }
        }
        // How far a pixel lies inside the sheet's edge on `side`, and on
        // the nearest side.
        func inside(_ side: Int, _ x: Int, _ y: Int) -> Int { inward(side, x, y) - offset[side][along(side, x, y)] }
        func insideDepth(_ x: Int, _ y: Int) -> Int { (0..<4).map { inside($0, x, y) }.min()! }

        // The paper beside each stretch of each side.
        let stretch = max(8, Int((Double(edgeStretchAt300) * Double(page.resolution) / 300).rounded()))
        var references: [[[Double]]] = []
        if !mono {
            for side in 0..<4 {
                var blocks: [[Double]] = []
                for start in stride(from: 0, to: length(side), by: stretch) {
                    var values: [[Double]] = []
                    for a in start..<min(length(side), start + stretch) {
                        let o = offset[side][a]
                        // A stride, since on a very small page the bounds cross.
                        for d in stride(from: o + margin / 2, to: min(o + 2 * margin, (side < 2 ? h : w) / 2), by: 1) {
                            let i = index(side, a, d)
                            values.append((0..<n).map { Double(pixels[i * n + $0]) })
                        }
                    }
                    let light = values.sorted { $0.reduce(0, +) > $1.reduce(0, +) }.prefix(max(1, values.count / 4))
                    blocks.append((0..<n).map { k in
                        let v = light.map { $0[k] }.sorted()
                        return v.isEmpty ? 255 : v[v.count / 2]
                    })
                }
                references.append(blocks)
            }
        }
        func reference(_ x: Int, _ y: Int) -> [Double] {
            let side = (0..<4).min { inward($0, x, y) < inward($1, x, y) }!
            return references[side][along(side, x, y) / stretch]
        }
        func paint(_ i: Int) {
            let x = i % w, y = i / w
            if mono {
                pixels[y * rowBytes + x / 8] |= 0x80 >> UInt8(x % 8)
            } else {
                let r = reference(x, y)
                for k in 0..<n { pixels[i * n + k] = UInt8(min(255, max(0, r[k].rounded()))) }
            }
        }

        // The band: from the border to just past the margin inside the
        // sheet's edge.
        var band: [Int] = []
        for side in 0..<4 {
            for a in 0..<length(side) {
                for d in 0...min(deep + margin, (side < 2 ? h : w) / 2) where d <= offset[side][a] + margin {
                    band.append(index(side, a, d))
                }
            }
        }
        var inBand = [Bool](repeating: false, count: w * h)
        for i in band { inBand[i] = true }
        band = (0..<(w * h)).filter { inBand[$0] }
        for i in band where outside[i] { paint(i) }

        // The regions that differ from the paper beside them.
        func luminance(_ v: [Double]) -> Double { v.reduce(0, +) / Double(v.count) }
        func color(_ i: Int) -> [Double] { (0..<n).map { Double(pixels[i * n + $0]) } }
        func differs(_ i: Int) -> Bool {
            if mono { return pixels[(i / w) * rowBytes + (i % w) / 8] & (0x80 >> UInt8(i % w % 8)) == 0 }
            let r = reference(i % w, i / w), v = color(i)
            let lr = luminance(r), lv = luminance(v)
            if lv < edgeDarker * lr { return true }
            guard n == 3 else { return false }
            var sum = 0.0
            for k in 0..<3 {
                let d = (v[k] - lv) - (r[k] - lr)
                sum += d * d
            }
            return sum > (edgeChroma * lr) * (edgeChroma * lr)
        }
        func darkish(_ i: Int) -> Bool {
            if mono { return false }
            return luminance(color(i)) < rimLevel * luminance(reference(i % w, i / w))
        }
        var differing = [Bool](repeating: false, count: w * h)
        for i in band where !outside[i] && differs(i) { differing[i] = true }
        // Touching: close to the border or to what lies outside the sheet.
        let touch = max(1, Int((Double(edgeTouchAt300) * Double(page.resolution) / 300).rounded()))
        var near = [Bool](repeating: false, count: w * h)
        for i in band where differing[i] {
            let x = i % w, y = i / w
            if depth(x, y) <= touch { near[i] = true; continue }
            outer: for dy in -touch...touch {
                for dx in -touch...touch {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0, nx < w, ny >= 0, ny < h, outside[ny * w + nx] { near[i] = true; break outer }
                }
            }
        }

        // Each side's strip by itself, so that the shadows of two sides,
        // which meet at the corners, are judged apart, and stretch by
        // stretch along it, so that a shadow running along the whole side
        // is not kept for touching print in one place. Each stretch looks
        // half a stretch further on both sides, so that print crossing its
        // ends is seen whole. A pixel that print reaching into the page
        // holds on any side stays.
        var marked = [UInt8](repeating: 0, count: w * h) // 1 paint, 2 keep
        var stamp = [Int32](repeating: 0, count: w * h)
        var current: Int32 = 0
        var stack: [Int] = [], region: [Int] = []
        for side in 0..<4 {
            for core in stride(from: 0, to: length(side), by: stretch) {
                let coreEnd = min(length(side), core + stretch)
                let window = max(0, core - stretch / 2)..<min(length(side), coreEnd + stretch / 2)
                // Floods of this stretch have stamps from here on.
                let first = current + 1
                for a in core..<coreEnd {
                    let o = offset[side][a]
                    for d in o...(o + margin) {
                        let start = index(side, a, d)
                        guard differing[start], stamp[start] < first else { continue }
                        current += 1
                        region.removeAll(keepingCapacity: true)
                        stack.append(start)
                        stamp[start] = current
                        var reaches = false, touches = false
                        while let i = stack.popLast() {
                            region.append(i)
                            let x = i % w, y = i / w
                            // Past the margin on this side and on every
                            // other: a shadow along the next side crosses
                            // this strip's inner line in the corner.
                            if inside(side, x, y) >= margin, insideDepth(x, y) >= margin { reaches = true }
                            if near[i] { touches = true }
                            for dy in -1...1 {
                                for dx in -1...1 where dx != 0 || dy != 0 {
                                    let nx = x + dx, ny = y + dy
                                    guard nx >= 0, nx < w, ny >= 0, ny < h, window.contains(along(side, nx, ny)) else { continue }
                                    let j = ny * w + nx
                                    guard stamp[j] != current, differing[j], inside(side, nx, ny) <= margin else { continue }
                                    stamp[j] = current
                                    stack.append(j)
                                }
                            }
                        }
                        for i in region where (core..<coreEnd).contains(along(side, i % w, i / w)) {
                            if reaches { marked[i] = 2 } else if touches, marked[i] == 0 { marked[i] = 1 }
                        }
                    }
                }
            }
        }
        var painted: [Int] = []
        for i in band where marked[i] == 1 { painted.append(i) }
        for i in painted { paint(i) }
        // The shadow's soft rim beside what was painted.
        var front = painted
        for _ in 0..<rimGrowth where !mono {
            var next: [Int] = []
            for i in front {
                let x = i % w, y = i / w
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let j = ny * w + nx
                        if inBand[j], insideDepth(nx, ny) < margin, marked[j] == 0, !differing[j], !outside[j], darkish(j) {
                            marked[j] = 1
                            paint(j)
                            next.append(j)
                        }
                    }
                }
            }
            front = next
        }
        return RasterPage(kind: page.kind, width: w, height: h, resolution: page.resolution, pixels: pixels)
    }

    /// Removes black components (8-connected) of fewer than `minimum`
    /// pixels, and long thin ones along the border.
    static func removeComponents(_ page: RasterPage, minimum: Double) -> (RasterPage, Int, Int) {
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
            let speck = Double(component.count) < minimum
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
