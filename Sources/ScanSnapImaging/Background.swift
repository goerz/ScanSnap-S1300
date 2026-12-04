// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Background normalization after Leptonica's pixBackgroundNorm: divide the
// page into tiles, estimate the paper in each tile from its background pixels
// only, fill the tiles that have none from their neighbors, smooth the map,
// and divide the page by it (Docs/processing.md, "The paper"). Large dark
// areas (photographs, black boxes, reverse type) have no background pixels,
// so they are filled from around them and survive.

import Foundation
import ScanSnapCore

public enum Background {
    /// What the page's background is, and what was done.
    public struct Result: Sendable {
        public enum Decision: String, Sendable {
            /// Flattened to white.
            case white
            /// Tones kept.
            case keep
        }

        public let decision: Decision
        /// Why, in a few words (for -v and processing.toml).
        public let reason: String
        /// The paper color, from the tile map (median of the tiles with
        /// background), or nil when too few tiles have any.
        public let paper: (Double, Double, Double)?
        /// The share of tiles with background of their own.
        public let coverage: Double
        /// The page is on paper whose channels differ by more than
        /// `neutralSpread`.
        public var tinted = false
        /// When flattened: the paper's noise per channel (the median over
        /// the tiles of the standard deviation of their background pixels),
        /// and the share of the paper level that became 255.
        public var noise: (Double, Double, Double)? = nil
        public var whitePoint: (Double, Double, Double)? = nil
    }

    /// Tiles of 4 mm at 300 dpi.
    static let tileAt300 = 48
    /// A tile has background when this share of its pixels is background.
    static let minimumShare = 0.3
    /// Pixels darker than this share of the page's paper level are not
    /// background: a light shaded box (0.85) keeps its shade, while the
    /// sensor's unevenness across the width (6 to 8 percent) stays inside.
    static let backgroundFloor = 0.88
    /// Paper is neutral when its channels differ by at most this share of
    /// its level. White paper reads within 1.1 percent on both heads.
    static let neutralSpread = 0.03
    /// The page has a paper background when this share of its tiles do.
    static let paperCoverage = 0.4
    /// The white point (Docs/processing.md, "The paper"): the paper less this
    /// many times its noise becomes 255, so that the paper's grain goes
    /// white; held between these shares of the paper level.
    static let whiteNoise = 2.5
    static let whiteRange = 0.93...0.97

    /// The tile map: per tile the background color, or nil.
    struct TileMap {
        let tile: Int
        let columns: Int
        let rows: Int
        var values: [(Double, Double, Double)?]
        /// The paper's noise per channel: the median over the tiles with
        /// background of its standard deviation there.
        var noise: (Double, Double, Double) = (0, 0, 0)
    }

    static func tileMap(_ page: RasterPage) -> (map: TileMap, paperLevel: Double) {
        let tile = max(8, Int((Double(tileAt300) * Double(page.resolution) / 300).rounded()))
        let columns = (page.width + tile - 1) / tile, rows = (page.height + tile - 1) / tile
        let channels = page.components
        let pixels = page.pixels, w = page.width
        func luminance(_ i: Int) -> Double {
            channels == 1 ? Double(pixels[i]) : (Double(pixels[i]) + Double(pixels[i + 1]) + Double(pixels[i + 2])) / 3
        }
        // The page's paper level: the median of the tiles' 90th percentiles.
        var tileP90 = [Double](repeating: 0, count: columns * rows)
        var levels: [Double] = []
        for ty in 0..<rows {
            for tx in 0..<columns {
                levels.removeAll(keepingCapacity: true)
                for y in stride(from: ty * tile, to: min(page.height, (ty + 1) * tile), by: 2) {
                    for x in stride(from: tx * tile, to: min(w, (tx + 1) * tile), by: 2) {
                        levels.append(luminance((y * w + x) * channels))
                    }
                }
                levels.sort()
                tileP90[ty * columns + tx] = levels[Int(0.9 * Double(levels.count - 1))]
            }
        }
        let paperLevel = tileP90.sorted()[tileP90.count / 2]
        let floor = backgroundFloor * paperLevel

        var values: [(Double, Double, Double)?] = Array(repeating: nil, count: columns * rows)
        var deviations: [(Double, Double, Double)] = []
        for ty in 0..<rows {
            for tx in 0..<columns {
                let p90 = tileP90[ty * columns + tx]
                let low = max(floor, p90 - 20), high = p90 + 12
                var sum = (0.0, 0.0, 0.0), squares = (0.0, 0.0, 0.0), count = 0, total = 0
                for y in ty * tile..<min(page.height, (ty + 1) * tile) {
                    for x in tx * tile..<min(w, (tx + 1) * tile) {
                        let i = (y * w + x) * channels
                        total += 1
                        let l = luminance(i)
                        guard l >= low && l <= high else { continue }
                        if channels == 1 {
                            sum.0 += l
                            squares.0 += l * l
                        } else {
                            let v = (Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
                            sum = (sum.0 + v.0, sum.1 + v.1, sum.2 + v.2)
                            squares = (squares.0 + v.0 * v.0, squares.1 + v.1 * v.1, squares.2 + v.2 * v.2)
                        }
                        count += 1
                    }
                }
                guard Double(count) >= minimumShare * Double(total) else { continue }
                let n = Double(count)
                values[ty * columns + tx] = channels == 1 ? (sum.0 / n, sum.0 / n, sum.0 / n) : (sum.0 / n, sum.1 / n, sum.2 / n)
                func sd(_ s: Double, _ q: Double) -> Double { (max(0, q / n - (s / n) * (s / n))).squareRoot() }
                let d0 = sd(sum.0, squares.0)
                deviations.append(channels == 1 ? (d0, d0, d0) : (d0, sd(sum.1, squares.1), sd(sum.2, squares.2)))
            }
        }
        var map = TileMap(tile: tile, columns: columns, rows: rows, values: values)
        if !deviations.isEmpty {
            func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
            map.noise = (median(deviations.map(\.0)), median(deviations.map(\.1)), median(deviations.map(\.2)))
        }
        return (map, paperLevel)
    }

    /// Fills the tiles without background from their neighbors, ring by
    /// ring, then smooths with a 3 x 3 mean.
    static func filled(_ map: TileMap) -> [(Double, Double, Double)] {
        var values = map.values
        let c = map.columns, r = map.rows
        var missing = values.indices.filter { values[$0] == nil }
        while !missing.isEmpty {
            var next: [(Int, (Double, Double, Double))] = []
            for i in missing {
                let x = i % c, y = i / c
                var sum = (0.0, 0.0, 0.0), n = 0.0
                for dy in -1...1 {
                    for dx in -1...1 where (dx, dy) != (0, 0) {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < c, ny >= 0, ny < r, let v = values[ny * c + nx] else { continue }
                        sum = (sum.0 + v.0, sum.1 + v.1, sum.2 + v.2)
                        n += 1
                    }
                }
                if n > 0 { next.append((i, (sum.0 / n, sum.1 / n, sum.2 / n))) }
            }
            guard !next.isEmpty else { break }
            for (i, v) in next { values[i] = v }
            missing = missing.filter { values[$0] == nil }
        }
        let plain = values.map { $0 ?? (255, 255, 255) }
        return plain.indices.map { i in
            let x = i % c, y = i / c
            var sum = (0.0, 0.0, 0.0), n = 0.0
            for dy in -1...1 {
                for dx in -1...1 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < c, ny >= 0, ny < r else { continue }
                    let v = plain[ny * c + nx]
                    sum = (sum.0 + v.0, sum.1 + v.1, sum.2 + v.2)
                    n += 1
                }
            }
            return (sum.0 / n, sum.1 / n, sum.2 / n)
        }
    }

    /// Decides per `setting` (and per page for "auto") and flattens the
    /// page to white when so decided. `force` flattens whatever the
    /// setting says (black-and-white pages).
    public static func process(_ page: RasterPage, setting: Settings.Background, force: Bool = false)
        -> (page: RasterPage, result: Result) {
        guard page.kind != .mono else {
            return (page, Result(decision: .keep, reason: "black and white", paper: nil, coverage: 0))
        }
        let (map, _) = tileMap(page)
        let known = map.values.compactMap { $0 }
        let coverage = Double(known.count) / Double(map.values.count)
        var paper: (Double, Double, Double)?
        if !known.isEmpty {
            func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
            paper = (median(known.map(\.0)), median(known.map(\.1)), median(known.map(\.2)))
        }
        var tinted = false
        if let p = paper, coverage >= paperCoverage {
            let level = max(p.0, p.1, p.2)
            tinted = (level - min(p.0, p.1, p.2)) / level > neutralSpread
        }
        var decision: Result.Decision
        var reason: String
        switch (setting, force) {
        case (_, true):
            (decision, reason) = (.white, "flattened for black and white")
        case (.white, _):
            (decision, reason) = (.white, "background = white")
        case (.keep, _):
            (decision, reason) = (.keep, "background = keep")
        case (.auto, _):
            if coverage < paperCoverage || paper == nil {
                (decision, reason) = (.keep, String(format: "no paper background (%.0f%% of the page)", coverage * 100))
            } else {
                let p = paper!
                let level = max(p.0, p.1, p.2)
                let spread = (level - min(p.0, p.1, p.2)) / level
                if spread <= neutralSpread {
                    (decision, reason) = (.white, String(format: "neutral paper (channels within %.1f%%)", spread * 100))
                } else {
                    (decision, reason) = (.keep, String(format: "tinted paper (channels %.1f%% apart)", spread * 100))
                }
            }
        }
        var result = Result(decision: decision, reason: reason, paper: paper, coverage: coverage, tinted: tinted)
        guard decision == .white else { return (page, result) }
        result.noise = map.noise
        result.whitePoint = whitePoint(paper: paper ?? (255, 255, 255), noise: map.noise)
        return (flatten(page, map: map), result)
    }

    /// The flattened page with the white point set: each channel divided
    /// by its share. Only for the output: the measurements (ink, faint
    /// marks, the color mode) work on the flattened page, whose paper is at
    /// 255 on average.
    public static func whitened(_ page: RasterPage, white: (Double, Double, Double)) -> RasterPage {
        guard page.kind != .mono else { return page }
        let channels = page.components
        let tables = [white.0, white.1, white.2].map { share in
            (0...255).map { UInt8(min(255, (Double($0) / share).rounded())) }
        }
        var pixels = page.pixels
        if channels == 1 {
            let table = tables[0]
            for i in pixels.indices { pixels[i] = table[Int(pixels[i])] }
        } else {
            for i in stride(from: 0, to: pixels.count, by: channels) {
                pixels[i] = tables[0][Int(pixels[i])]
                pixels[i + 1] = tables[1][Int(pixels[i + 1])]
                pixels[i + 2] = tables[2][Int(pixels[i + 2])]
            }
        }
        return RasterPage(kind: page.kind, width: page.width, height: page.height, resolution: page.resolution, pixels: pixels)
    }

    /// Per channel, the share of the paper level that becomes 255: the
    /// paper less `whiteNoise` times its noise, within `whiteRange`.
    static func whitePoint(paper: (Double, Double, Double), noise: (Double, Double, Double)) -> (Double, Double, Double) {
        func share(_ p: Double, _ n: Double) -> Double {
            min(whiteRange.upperBound, max(whiteRange.lowerBound, p > 0 ? 1 - whiteNoise * n / p : 1))
        }
        return (share(paper.0, noise.0), share(paper.1, noise.1), share(paper.2, noise.2))
    }

    /// Divides the page by the smoothed tile map, bilinearly interpolated
    /// between tile centers, so that the paper comes out at 255.
    static func flatten(_ page: RasterPage, map: TileMap) -> RasterPage {
        let smooth = filled(map)
        let c = map.columns, r = map.rows, tile = Double(map.tile)
        let channels = page.components, w = page.width, h = page.height
        // Gains per tile and channel.
        let gains: [(Double, Double, Double)] = smooth.map { v in
            channels == 1
                ? (255 / max(1, v.0), 0, 0)
                : (255 / max(1, v.0), 255 / max(1, v.1), 255 / max(1, v.2))
        }
        var out = page.pixels
        let source = page.pixels
        out.withUnsafeMutableBufferPointer { outBuffer in
            source.withUnsafeBufferPointer { inBuffer in
                nonisolated(unsafe) let o = outBuffer
                nonisolated(unsafe) let s = inBuffer
                DispatchQueue.concurrentPerform(iterations: (h + 31) / 32) { chunk in
                    for y in (chunk * 32)..<min(h, chunk * 32 + 32) {
                        let fy = min(max((Double(y) + 0.5) / tile - 0.5, 0), Double(r - 1))
                        let y0 = Int(fy), y1 = min(r - 1, y0 + 1), v = fy - Double(y0)
                        for x in 0..<w {
                            let fx = min(max((Double(x) + 0.5) / tile - 0.5, 0), Double(c - 1))
                            let x0 = Int(fx), x1 = min(c - 1, x0 + 1), u = fx - Double(x0)
                            let a = gains[y0 * c + x0], b = gains[y0 * c + x1], d = gains[y1 * c + x0], e = gains[y1 * c + x1]
                            let w00 = (1 - u) * (1 - v), w01 = u * (1 - v), w10 = (1 - u) * v, w11 = u * v
                            let i = (y * w + x) * channels
                            let g0 = a.0 * w00 + b.0 * w01 + d.0 * w10 + e.0 * w11
                            o[i] = UInt8(min(255, (Double(s[i]) * g0).rounded()))
                            if channels == 3 {
                                let g1 = a.1 * w00 + b.1 * w01 + d.1 * w10 + e.1 * w11
                                let g2 = a.2 * w00 + b.2 * w01 + d.2 * w10 + e.2 * w11
                                o[i + 1] = UInt8(min(255, (Double(s[i + 1]) * g1).rounded()))
                                o[i + 2] = UInt8(min(255, (Double(s[i + 2]) * g2).rounded()))
                            }
                        }
                    }
                }
            }
        }
        return RasterPage(kind: page.kind, width: w, height: h, resolution: page.resolution, pixels: out)
    }
}
