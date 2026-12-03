// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Sheet detection against the gray backing (processing.md §3): the backing
// level comes from the border strips of the frame, edge points from reading
// inward along scan lines until the value leaves the backing for paper, and
// each edge from a consensus line fit over its points (RANSAC: Fischler and
// Bolles, Comm. ACM 24, 1981), so that torn corners, punch holes, and text
// near the edge do not pull the fit.

import Foundation
import ScanSnapCore

/// A straight edge fitted to edge points. Top and bottom edges are
/// `y = offset + slope * x`; left and right edges are `x = offset + slope * y`.
public struct EdgeLine: Equatable, Sendable {
    public let offset: Double
    public let slope: Double
    /// The points that agree with the line, and all points found.
    public let inliers: Int
    public let candidates: Int

    public func value(at t: Double) -> Double { offset + slope * t }
}

/// What the detector found on one side of a sheet.
public struct SheetOutline: Equatable, Sendable {
    public enum Edge: String, CaseIterable, Sendable { case top, bottom, left, right }

    public let width: Int
    public let height: Int
    /// The luminance of the backing and of the paper (90th percentile).
    public let backing: Double
    public let paper: Double
    public let edges: [Edge: EdgeLine]

    /// The angle of an edge in degrees, as the rotation of the sheet that
    /// makes it: positive when the sheet is turned clockwise on screen
    /// (y down). A horizontal edge falling to the right and a vertical edge
    /// leaning to the left both give a positive angle.
    public func angle(_ edge: Edge) -> Double? {
        guard let line = edges[edge] else { return nil }
        let radians = edge == .top || edge == .bottom ? atan(line.slope) : -atan(line.slope)
        return radians * 180 / .pi
    }
}

public enum SheetDetector {
    /// Edge points are read on every `step`-th scan line.
    static let step = 8
    /// An edge point needs this many paper pixels in a row.
    static let run = 6

    /// Finds the sheet's edges. `side` matters for the top edge: the back
    /// head's frame starts at the sheet, so the back has no top edge to find.
    /// Returns nil when no border of the frame shows backing.
    public static func detect(_ page: RasterPage, side: Side) -> SheetOutline? {
        let image = Luminance(page)
        let w = image.width, h = image.height
        guard w > 64, h > 64 else { return nil }

        let paper = percentile(sample(image, x: w / 4..<(3 * w / 4), y: h / 4..<(3 * h / 4), every: 4), 0.9)
        let strips = [
            sample(image, x: w / 8..<(7 * w / 8), y: 2..<10, every: 2),
            sample(image, x: w / 8..<(7 * w / 8), y: (h - 10)..<(h - 2), every: 2),
            sample(image, x: 1..<5, y: h / 8..<(7 * h / 8), every: 2),
            sample(image, x: (w - 5)..<(w - 1), y: h / 8..<(7 * h / 8), every: 2),
        ].map { percentile($0, 0.5) }
        let dark = strips.filter { $0 < paper - 20 }
        guard !dark.isEmpty else { return nil }
        let backing = percentile(dark, 0.5)
        let margin = paper - backing
        var edges: [SheetOutline.Edge: EdgeLine] = [:]
        for edge in SheetOutline.Edge.allCases {
            if edge == .top && side == .back { continue }
            let points = edgePoints(image, edge: edge, backing: backing, margin: margin)
            if let line = fitLine(points) { edges[edge] = line }
        }
        return SheetOutline(width: w, height: h, backing: backing, paper: paper, edges: edges)
    }

    /// Points `(t, position)`: `t` is the column for top and bottom edges and
    /// the row for left and right ones; `position` is the first paper pixel.
    ///
    /// Most edges cast a thin shadow on the backing, darker than the backing
    /// (100 to 170 against 181 on the front). Reading inward, a shadow pixel
    /// followed within four pixels by paper (six pixels averaging above the
    /// backing) puts the edge one pixel after the first paper pixel, which
    /// is still half shadow. Without a shadow the edge is the first of six
    /// pixels in a row above a threshold, so that noise (sd about 3) cannot
    /// trigger it: half way from backing to paper, the usual edge position on
    /// a soft ramp such as the front's trailing edge (paper to backing over
    /// some 25 rows), except at the top. The paper right after the leading
    /// edge reads 25 to 40 counts dark, at times barely above the backing,
    /// so the top uses a quarter of the margin.
    static func edgePoints(_ image: Luminance, edge: SheetOutline.Edge, backing: Double,
                           margin: Double) -> [(Double, Double)] {
        let threshold = backing + (edge == .top ? 0.25 : 0.5) * margin
        let borderIsBacking = backing + 0.12 * margin
        let shadow = backing - 12
        let aboveBacking = backing + 7
        let w = image.width, h = image.height
        let horizontal = edge == .top || edge == .bottom
        // Side edges are read on the middle 80 percent of the sheet: the
        // sheet can shift sideways as it enters the rollers (5 px in the
        // first 8 percent, seen on 2026-12-03), and the angle is the feed's
        // average. The front frame's 150-row lead-in puts the sheet's top at
        // about 4 percent of the frame.
        let lines = horizontal ? stride(from: w / 20, to: w - w / 20, by: step)
            : stride(from: Int(0.13 * Double(h)), to: Int(0.9 * Double(h)), by: step)
        let depth = horizontal ? h / 3 : w / 4
        var points: [(Double, Double)] = []
        for t in lines {
            // The pixel `i` steps in from the border.
            func value(_ i: Int) -> Double {
                switch edge {
                case .top: image[t, i]
                case .bottom: image[t, h - 1 - i]
                case .left: image[i, t]
                case .right: image[w - 1 - i, t]
                }
            }
            // The edge is visible only where the border shows backing.
            guard (value(0) + value(1) + value(2)) / 3 <= borderIsBacking else { continue }
            var count = 0
            var found: Int?
            scan: for i in 0..<depth {
                if value(i) < shadow {
                    for k in (i + 1)...(i + 4) where k + run <= depth && value(k) > aboveBacking {
                        let mean = (k..<(k + run)).reduce(0.0) { $0 + value($1) } / Double(run)
                        if mean > aboveBacking {
                            found = k + 1
                            break scan
                        }
                    }
                }
                if value(i) > threshold {
                    count += 1
                    if count == run {
                        found = i - run + 1
                        break scan
                    }
                } else {
                    count = 0
                }
            }
            if let first = found {
                let position = switch edge {
                case .top, .left: first
                case .bottom: h - 1 - first
                case .right: w - 1 - first
                }
                points.append((Double(t), Double(position)))
            }
        }
        return points
    }

    /// A consensus line fit: the two-point line with the most points within
    /// `tolerance`, refined by least squares over those points. Nil when
    /// fewer than 20 points, or fewer than 40 percent, agree.
    static func fitLine(_ points: [(Double, Double)], tolerance: Double = 1.5, iterations: Int = 200) -> EdgeLine? {
        guard points.count >= 20 else { return nil }
        var random = SplitMix(seed: 1)
        var best: [Bool] = []
        var bestCount = 0
        for _ in 0..<iterations {
            let i = random.next(points.count), j = random.next(points.count)
            guard points[i].0 != points[j].0 else { continue }
            let slope = (points[j].1 - points[i].1) / (points[j].0 - points[i].0)
            let offset = points[i].1 - slope * points[i].0
            let inliers = points.map { abs($0.1 - (offset + slope * $0.0)) < tolerance }
            let count = inliers.count { $0 }
            if count > bestCount {
                bestCount = count
                best = inliers
            }
        }
        guard bestCount >= max(20, Int(0.4 * Double(points.count))) else { return nil }
        let chosen = zip(points, best).filter(\.1).map(\.0)
        let n = Double(chosen.count)
        let mt = chosen.reduce(0) { $0 + $1.0 } / n
        let mp = chosen.reduce(0) { $0 + $1.1 } / n
        var stt = 0.0, stp = 0.0
        for (t, p) in chosen {
            stt += (t - mt) * (t - mt)
            stp += (t - mt) * (p - mp)
        }
        guard stt > 0 else { return nil }
        let slope = stp / stt
        return EdgeLine(offset: mp - slope * mt, slope: slope, inliers: chosen.count, candidates: points.count)
    }

    static func sample(_ image: Luminance, x: Range<Int>, y: Range<Int>, every: Int) -> [Double] {
        var values: [Double] = []
        for row in stride(from: y.lowerBound, to: y.upperBound, by: every) {
            for column in stride(from: x.lowerBound, to: x.upperBound, by: every) {
                values.append(image[column, row])
            }
        }
        return values
    }

    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(fraction * Double(sorted.count)))]
    }
}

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
}

/// A small, fixed-seed generator, so that the consensus fit is repeatable.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next(_ bound: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Int(z % UInt64(bound))
    }
}
