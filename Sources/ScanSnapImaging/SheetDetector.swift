// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Sheet detection (Docs/processing.md, "Finding the sheet"): the sheet is
// whatever is not backing. The backing's color and noise come from a strip of
// the frame that shows only backing (the lead-in before the sheet on the
// front head, the run-out after it on the back head). On a copy reduced by
// averaging, a pixel is sheet when any channel leaves the backing by more
// than the noise allows, in either direction, so that blue or gray paper and
// dark pictures count as well as white paper. The sheet is the largest
// connected region, with its holes filled. Each edge point is then placed on
// the full-resolution scan line near that region's boundary: just inside the
// shadow line the edge casts, where there is one, or at the first clear
// departure from the local backing. Each edge is a consensus line fit over
// its points (RANSAC: Fischler and Bolles, Comm. ACM 24, 1981), so that torn
// corners, punch holes, and print at the edge do not pull the fit.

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
    /// The edge points, `(t, position)`, for the extent of an edge that is
    /// not straight.
    public var points: [SIMD2<Double>] = []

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
    /// The edges taken over from the other side of the sheet.
    public var borrowed: Set<Edge> = []
    /// The side edges' points `(row, column)` along the whole sheet, corner
    /// to corner, for the dewarp; empty unless asked for. Never taken from
    /// the other side.
    public var traces: [Edge: [SIMD2<Double>]] = [:]

    /// The back head's frame is the front head's mirrored left to right
    /// (column x on one is column width - 1 - x on the other), and runs
    /// this far behind it along the feed, at 300 dpi: the trailing edge
    /// lies 152 to 164 rows earlier on the back's frame than on the
    /// front's (measured on 13 sheets; the median).
    public static let headOffsetAt300 = 158.0

    /// This side's outline with the edges it lacks taken from `other`, the
    /// outline of the other side of the same sheet; `own` nil takes all of
    /// them. The back never has a top edge: its frame starts on the sheet.
    public static func completed(_ own: SheetOutline?, other: SheetOutline?, side: Side, resolution: Int) -> SheetOutline? {
        guard let other else { return own }
        let width = own?.width ?? other.width
        guard other.width == width else { return own }
        let last = Double(width - 1)
        // Rows on this side's frame are rows on the other's plus `shift`.
        let shift = (side == .front ? 1 : -1) * headOffsetAt300 * Double(resolution) / 300
        var edges = own?.edges ?? [:]
        var borrowed = own?.borrowed ?? []
        func take(_ edge: Edge, from source: Edge) {
            guard edges[edge] == nil, let line = other.edges[source] else { return }
            var mirrored = switch edge {
            case .left, .right:
                // x = o + s y on the other frame, y' = y + shift, x' = last - x.
                EdgeLine(offset: last - line.offset + line.slope * shift, slope: -line.slope,
                         inliers: line.inliers, candidates: line.candidates)
            case .top, .bottom:
                // y = o + s x on the other frame, x' = last - x, y' = y + shift.
                EdgeLine(offset: line.offset + line.slope * last + shift, slope: -line.slope,
                         inliers: line.inliers, candidates: line.candidates)
            }
            mirrored.points = line.points.map { p in
                edge == .left || edge == .right ? SIMD2(p.x + shift, last - p.y) : SIMD2(last - p.x, p.y + shift)
            }
            edges[edge] = mirrored
            borrowed.insert(edge)
        }
        take(.left, from: .right)
        take(.right, from: .left)
        take(.bottom, from: .bottom)
        if side == .front { take(.top, from: .top) }
        var outline = SheetOutline(width: width, height: own?.height ?? other.height, backing: own?.backing ?? other.backing,
                                   paper: own?.paper ?? other.paper, edges: edges)
        outline.borrowed = borrowed
        outline.traces = own?.traces ?? [:]
        return outline
    }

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

/// Where the sheet ends, edge by edge, following the edge points (a running
/// median of five), so that a worn or bowed edge is traced and not only its
/// fitted line. Beyond the points the line's slope carries on.
public struct SheetBoundary: Sendable {
    struct Profile: Sendable {
        let ts: [Double]
        let positions: [Double]
        let slope: Double
        let line: EdgeLine

        init(_ line: EdgeLine) {
            self.line = line
            slope = line.slope
            let sorted = line.points.sorted { $0.x < $1.x }
            ts = sorted.map(\.x)
            let raw = sorted.map(\.y)
            positions = raw.indices.map { i in
                let window = raw[max(0, i - 2)...min(raw.count - 1, i + 2)].sorted()
                return window[window.count / 2]
            }
        }

        func position(at t: Double) -> Double {
            guard let first = ts.first, let last = ts.last else { return line.value(at: t) }
            if t <= first { return positions[0] + slope * (t - first) }
            if t >= last { return positions[positions.count - 1] + slope * (t - last) }
            var low = 0, high = ts.count - 1
            while high - low > 1 {
                let middle = (low + high) / 2
                if ts[middle] <= t { low = middle } else { high = middle }
            }
            let span = ts[high] - ts[low]
            let f = span > 0 ? (t - ts[low]) / span : 0
            return positions[low] + f * (positions[high] - positions[low])
        }
    }

    let profiles: [SheetOutline.Edge: Profile]

    public init(_ outline: SheetOutline) {
        profiles = outline.edges.mapValues(Profile.init)
    }

    /// Whether the frame position `(x, y)` (pixel `i` spans `i` to `i + 1`)
    /// lies on the sheet, give or take half a pixel.
    public func contains(x: Double, y: Double) -> Bool {
        if let p = profiles[.top], y < p.position(at: x) - 0.5 { return false }
        if let p = profiles[.bottom], y > p.position(at: x) + 1.5 { return false }
        if let p = profiles[.left], x < p.position(at: y) - 0.5 { return false }
        if let p = profiles[.right], x > p.position(at: y) + 1.5 { return false }
        return true
    }
}

public enum SheetDetector {
    /// Edge points are read on every `step`-th scan line, at 300 dpi.
    static let stepAt300 = 8
    /// The strip that shows only backing, along the feed.
    static let backingStripMM = 7.0
    /// A reduced pixel is sheet when a channel leaves the backing by this
    /// much (the glow of the backing next to the sheet's ends stays below 8).
    static let maskLevel = 12.0
    /// Along a scan line, a pixel darker than the local backing by this
    /// much is the edge's shadow.
    static let shadowDepth = 30.0
    /// The sheet is at least this share of the frame.
    static let minimumShare = 0.01
    /// A sheet whose median color is the backing's is still found when
    /// this share of it leaves the backing on the reduced copy.
    static let apartShare = 0.5

    /// Finds the sheet's edges. `side` matters for the top edge: the back
    /// head's frame starts at the sheet, so the back has no top edge to find.
    /// Returns nil when no backing or no sheet is found, or when the sheet
    /// fills the frame's width on some scan line (the backing was not told
    /// from the sheet).
    /// With `traceSides`, the outline also holds the side edges' points
    /// along the whole sheet (`SheetOutline.traces`).
    public static func detect(_ page: RasterPage, side: Side, traceSides: Bool = false) -> SheetOutline? {
        guard let context = context(page, side: side) else { return nil }
        var edges: [SheetOutline.Edge: EdgeLine] = [:]
        for edge in SheetOutline.Edge.allCases {
            if edge == .top && side == .back { continue }
            if let line = fitEdge(edgePoints(context, edge: edge), edge: edge, scale: context.scale) { edges[edge] = line }
        }
        var outline = SheetOutline(width: page.width, height: page.height,
                                   backing: context.backing.reduce(0, +) / Double(context.backing.count),
                                   paper: context.paper, edges: edges)
        if traceSides {
            for edge in [SheetOutline.Edge.left, .right] {
                guard let line = edges[edge] else { continue }
                outline.traces[edge] = edgePoints(context, edge: edge, along: traceRows(context, line: line, edges: edges))
                    .map { SIMD2($0.0, $0.1) }
            }
        }
        return outline
    }

    /// The top and bottom edges of a sheet that fills the frame's width, for
    /// the dewarp alone: nil unless the sheet touches both sides of the
    /// frame and both ends are found. `detect` gives no outline for such a
    /// sheet, so that it is neither cropped nor straightened by these edges.
    public static func ends(_ page: RasterPage, side: Side) -> SheetOutline? {
        guard side == .front, let context = context(page, side: side, fullWidth: true),
              context.region.minX == 0, context.region.maxX == context.rw - 1 else { return nil }
        var edges: [SheetOutline.Edge: EdgeLine] = [:]
        for edge in [SheetOutline.Edge.top, .bottom] {
            guard let line = fitEdge(edgePoints(context, edge: edge), edge: edge, scale: context.scale) else { return nil }
            edges[edge] = line
        }
        return SheetOutline(width: page.width, height: page.height,
                            backing: context.backing.reduce(0, +) / Double(context.backing.count),
                            paper: context.paper, edges: edges)
    }

    /// The scan lines on which a side edge is traced for the dewarp: from
    /// a little below the top corner on that side to a little above the
    /// bottom corner, where the ends' fitted lines (or the sheet region)
    /// put them.
    static func traceRows(_ c: Context, line: EdgeLine, edges: [SheetOutline.Edge: EdgeLine]) -> StrideTo<Int> {
        let step = max(1, Int((Double(stepAt300) * c.scale).rounded()))
        let pad = traceMarginMM / 25.4 * Double(c.page.resolution)
        let column = line.value(at: Double(c.page.height) / 2)
        let top = edges[.top]?.value(at: column) ?? Double(c.region.minY * c.f)
        let bottom = edges[.bottom]?.value(at: column) ?? Double((c.region.maxY + 1) * c.f)
        let first = max(0, Int((top + pad).rounded(.up)))
        let last = min(c.page.height, Int((bottom - pad).rounded(.down)))
        return stride(from: first, to: max(first, last), by: step)
    }

    /// How far from the sheet's corners the dewarp's trace of a side edge
    /// starts and ends: the corners are rounded or torn, and the ends cast
    /// their shadows there.
    static let traceMarginMM = 3.0

    /// The backing, the sheet region, and the paper of a frame. With
    /// `fullWidth`, a sheet region as wide as the frame is kept.
    static func context(_ page: RasterPage, side: Side, fullWidth: Bool = false) -> Context? {
        guard page.kind != .mono, page.width > 64, page.height > 64 else { return nil }
        let w = page.width, h = page.height, channels = page.components
        let scale = Double(page.resolution) / 300
        let pixels = page.pixels
        func value(_ x: Int, _ y: Int, _ c: Int) -> Double { Double(pixels[(y * w + x) * channels + c]) }

        // The backing: the most common luminance in the strip, and the
        // channels and noise of the pixels near it.
        let stripRows = max(8, Int(backingStripMM / 25.4 * Double(page.resolution)))
        let strip = side == .front ? 2..<min(h, stripRows) : max(0, h - stripRows)..<(h - 2)
        var histogram = [Int](repeating: 0, count: 256)
        for y in strip {
            for x in stride(from: 0, to: w, by: 2) {
                var sum = 0.0
                for c in 0..<channels { sum += value(x, y, c) }
                histogram[Int(sum / Double(channels))] += 1
            }
        }
        let total = histogram.reduce(0, +)
        let mode = histogram.indices.max { histogram[$0] < histogram[$1] }!
        let near = (max(0, mode - 12)...min(255, mode + 12)).reduce(0) { $0 + histogram[$1] }
        guard total > 0, Double(near) >= 0.3 * Double(total) else { return nil }
        var samples = [[Double]](repeating: [], count: channels)
        for y in strip {
            for x in stride(from: 0, to: w, by: 2) {
                var sum = 0.0
                for c in 0..<channels { sum += value(x, y, c) }
                guard abs(sum / Double(channels) - Double(mode)) <= 12 else { continue }
                for c in 0..<channels { samples[c].append(value(x, y, c)) }
            }
        }
        let backing = samples.map { percentile($0, 0.5) }
        let noise = zip(samples, backing).map { values, center in 1.4826 * percentile(values.map { abs($0 - center) }, 0.5) }

        // The reduced copy and its mask.
        let f = max(1, Int((4 * scale).rounded()))
        let rw = w / f, rh = h / f
        var mask = [Bool](repeating: false, count: rw * rh)
        let level = max(maskLevel, 6 * (noise.max() ?? 0) / Double(f))
        for ry in 0..<rh {
            for rx in 0..<rw {
                var deviation = 0.0
                for c in 0..<channels {
                    var sum = 0.0
                    for dy in 0..<f {
                        for dx in 0..<f { sum += value(rx * f + dx, ry * f + dy, c) }
                    }
                    deviation = max(deviation, abs(sum / Double(f * f) - backing[c]))
                }
                mask[ry * rw + rx] = deviation > level
            }
        }
        let apart = mask
        mask = close(mask, w: rw, h: rh)
        guard let region = largestRegion(mask, w: rw, h: rh),
              Double(region.count) >= minimumShare * Double(rw * rh) else { return nil }
        let sheet = filled(region.mask, w: rw, h: rh)
        // As wide as the frame on some scan line: the backing was not told
        // apart. A slanted sheet close to both sides, whose side shadows
        // reach the frame's border, touches one side near its top and the
        // other near its bottom, and is kept.
        guard fullWidth || !spansTheFrame(region, w: rw) else { return nil }

        // The paper: the 90th percentile of the luminance inside the sheet.
        var inside: [Double] = []
        var colors = [[Double]](repeating: [], count: channels)
        for ry in stride(from: region.minY + 4, to: region.maxY - 3, by: 3) {
            for rx in stride(from: region.minX + 4, to: region.maxX - 3, by: 3) where sheet[ry * rw + rx] {
                var sum = 0.0
                for c in 0..<channels {
                    let v = value(rx * f + f / 2, ry * f + f / 2, c)
                    sum += v
                    colors[c].append(v)
                }
                inside.append(sum / Double(channels))
            }
        }
        // A sheet whose paper (the median color inside) is the backing's
        // color was not told apart either, unless most of it leaves the
        // backing on the reduced copy: print so dense that the median falls
        // on it, as on a ruled grid, where the paper between the lines
        // reads near the backing.
        func mostlyApart() -> Bool {
            var told = 0, all = 0
            for ry in (region.minY + 4)..<max(region.minY + 4, region.maxY - 3) {
                for rx in (region.minX + 4)..<max(region.minX + 4, region.maxX - 3) where sheet[ry * rw + rx] {
                    all += 1
                    if apart[ry * rw + rx] { told += 1 }
                }
            }
            return all > 0 && Double(told) >= apartShare * Double(all)
        }
        guard !inside.isEmpty,
              zip(colors, backing).contains(where: { abs(percentile($0, 0.5) - $1) > level }) || mostlyApart()
        else { return nil }
        return Context(page: page, backing: backing, noise: noise, sheet: sheet, f: f, rw: rw, rh: rh,
                       region: region, scale: scale, paper: percentile(inside, 0.9))
    }

    struct Context {
        let page: RasterPage
        let backing: [Double]
        let noise: [Double]
        let sheet: [Bool]
        let f: Int, rw: Int, rh: Int
        let region: Region
        let scale: Double
        let paper: Double
    }

    /// Points `(t, position)`: `t` is the column for top and bottom edges and
    /// the row for left and right ones; `position` is the first sheet pixel.
    ///
    /// Each scan line is read inward from a little outside the boundary of
    /// the sheet region, against the backing just outside it. A pixel
    /// darker than that backing by `shadowDepth`, or a three-pixel run that
    /// leaves it in any channel by more than the noise allows, starts the
    /// edge. When it is dark (a shadow line, 60 to 120 counts dark at the
    /// sheet's ends and some 20 along its sides), the edge is the first
    /// pixel within a few that is back up near the backing or above it:
    /// paper. When the dark continues, the sheet itself is dark there, and
    /// the edge is where the dark starts.
    ///
    /// `along` replaces the scan lines read, for the dewarp's trace.
    static func edgePoints(_ c: Context, edge: SheetOutline.Edge, along: StrideTo<Int>? = nil) -> [(Double, Double)] {
        let page = c.page
        let w = page.width, h = page.height, channels = page.components
        let pixels = page.pixels
        let horizontal = edge == .top || edge == .bottom
        let step = max(1, Int((Double(stepAt300) * c.scale).rounded()))
        let r = c.region
        // Top and bottom are read across the middle 90 percent of the
        // sheet; the sides on the middle 80 percent of its length, since
        // the sheet can shift sideways as it enters the rollers.
        let lines: StrideTo<Int> = along ?? (horizontal
            ? stride(from: (r.minX * c.f) + (r.maxX - r.minX) * c.f / 20, to: (r.maxX * c.f) - (r.maxX - r.minX) * c.f / 20, by: step)
            : stride(from: (r.minY * c.f) + (r.maxY - r.minY) * c.f / 10, to: (r.maxY * c.f) - (r.maxY - r.minY) * c.f / 10, by: step))
        let length = horizontal ? h : w
        let before = 3 * c.f, after = Int(48 * c.scale) + 3 * c.f
        let reference = Int(24 * c.scale)
        let run = 3
        let level = max(maskLevel, 5 * (c.noise.max() ?? 0) / Double(run).squareRoot())
        let back = Int(24 * c.scale) + 2
        var points: [(Double, Double)] = []
        var channel = [[Double]](repeating: [Double](repeating: 0, count: length), count: channels)
        for t in lines {
            // The boundary of the sheet region on this line, from outside.
            let rt = min(t / c.f, (horizontal ? c.rw : c.rh) - 1)
            var boundary: Int?
            let reducedLength = horizontal ? c.rh : c.rw
            for i in 0..<reducedLength {
                let (rx, ry) = switch edge {
                case .top: (rt, i)
                case .bottom: (rt, c.rh - 1 - i)
                case .left: (i, rt)
                case .right: (c.rw - 1 - i, rt)
                }
                if c.sheet[ry * c.rw + rx] { boundary = i; break }
            }
            guard let boundary else { continue }
            // The line's pixels, from the border inward.
            for i in 0..<length {
                let (x, y) = switch edge {
                case .top: (t, i)
                case .bottom: (t, h - 1 - i)
                case .left: (i, t)
                case .right: (w - 1 - i, t)
                }
                guard x < w, y < h else { continue }
                for k in 0..<channels { channel[k][i] = Double(pixels[(y * w + x) * channels + k]) }
            }
            func luminance(_ i: Int) -> Double { (0..<channels).reduce(0.0) { $0 + channel[$1][i] } / Double(channels) }
            // The border must show backing: on the reduced copy, or, where
            // the edge's shadow reaches the frame's border, in the line's
            // first pixels, which are then no lighter than the backing.
            if boundary < 2, (luminance(0) + luminance(1)) / 2 > c.backing.reduce(0, +) / Double(channels) + level { continue }
            let start = max(0, boundary * c.f - before)
            let end = min(length - run - back, boundary * c.f + after)
            guard end > start else { continue }
            // The backing just outside.
            let outside = max(0, start - reference)..<start
            let local: [Double] = outside.count >= 4
                ? (0..<channels).map { k in percentile(outside.map { channel[k][$0] }, 0.5) }
                : c.backing
            let localLuminance = local.reduce(0, +) / Double(channels)
            func mean(_ k: Int, _ i: Int) -> Double { (i..<(i + run)).reduce(0.0) { $0 + channel[k][$1] } / Double(run) }
            func meanLuminance(_ i: Int) -> Double { (0..<channels).reduce(0.0) { $0 + mean($1, i) } / Double(channels) }
            var found: Int?
            for i in start..<end {
                let shadow = luminance(i) < localLuminance - shadowDepth
                let departs = (0..<channels).contains { abs(mean($0, i) - local[$0]) > level }
                guard shadow || departs else { continue }
                if shadow || meanLuminance(i) < localLuminance {
                    // Dark: a shadow line, or dark sheet. The edge is the
                    // steepest rise that follows within a few pixels, up to
                    // a channel near the backing or above it (paper after a
                    // shadow, blue paper after its reddish shadow), or out
                    // of a deep shadow, which only a sheet's end casts.
                    // Dark print at the edge has neither, and starts the
                    // sheet.
                    let deep = (i..<(i + back)).contains { luminance($0) < localLuminance - 2 * shadowDepth }
                    var best: (at: Int, rise: Double)?
                    for k in (i + run)...(i + back) {
                        var rise = 0.0, reaches = false
                        for ch in 0..<channels {
                            let after = mean(ch, k)
                            rise = max(rise, after - mean(ch, k - run))
                            if after >= local[ch] - 8 { reaches = true }
                        }
                        if rise >= level, reaches || deep, rise > (best?.rise ?? 0) { best = (k, rise) }
                    }
                    found = best?.at ?? i
                } else {
                    // Light: half way to the paper a little further in,
                    // so that the glow of the backing beside the sheet's
                    // ends does not count as sheet, whether the paper is
                    // lighter than the backing or darker.
                    // The channel that tells paper from backing best.
                    let inside = (i + Int(16 * c.scale))..<min(length - run, i + Int(40 * c.scale))
                    var channelUsed = 0, contrast = 0.0, half = 0.0
                    if !inside.isEmpty {
                        for ch in 0..<channels {
                            let paperLevel = percentile(inside.map { mean(ch, $0) }, 0.5)
                            if abs(paperLevel - local[ch]) > abs(contrast) {
                                (channelUsed, contrast, half) = (ch, paperLevel - local[ch], (paperLevel + local[ch]) / 2)
                            }
                        }
                    }
                    if abs(contrast) > level {
                        // The mean over `run` pixels from k is centered on
                        // k + run / 2, where it crosses.
                        found = (i..<min(length - run, i + back + Int(16 * c.scale))).first {
                            contrast > 0 ? mean(channelUsed, $0) >= half : mean(channelUsed, $0) <= half
                        }.map { $0 + run / 2 } ?? i
                    } else {
                        found = i
                    }
                }
                break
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

    /// A region of the reduced mask: its pixels and bounding box.
    struct Region {
        let mask: [Bool]
        let count: Int
        let minX: Int, maxX: Int, minY: Int, maxY: Int
    }

    /// The largest 8-connected region of `mask`.
    static func largestRegion(_ mask: [Bool], w: Int, h: Int) -> Region? {
        var label = [Int32](repeating: 0, count: w * h)
        var best: (label: Int32, count: Int, box: (Int, Int, Int, Int))?
        var next: Int32 = 0
        var stack: [Int] = []
        for start in 0..<(w * h) where mask[start] && label[start] == 0 {
            next += 1
            label[start] = next
            stack.append(start)
            var count = 0
            var minX = w, maxX = 0, minY = h, maxY = 0
            while let i = stack.popLast() {
                count += 1
                let x = i % w, y = i / w
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let j = ny * w + nx
                        if mask[j] && label[j] == 0 {
                            label[j] = next
                            stack.append(j)
                        }
                    }
                }
            }
            if count > (best?.count ?? 0) { best = (next, count, (minX, maxX, minY, maxY)) }
        }
        guard let best else { return nil }
        return Region(mask: label.map { $0 == best.label }, count: best.count,
                      minX: best.box.0, maxX: best.box.1, minY: best.box.2, maxY: best.box.3)
    }

    /// Whether `region` reaches both sides of the frame on one scan line.
    static func spansTheFrame(_ region: Region, w: Int) -> Bool {
        guard region.minX == 0, region.maxX == w - 1 else { return false }
        return (region.minY...region.maxY).contains { region.mask[$0 * w] && region.mask[$0 * w + w - 1] }
    }

    /// The region with its holes: everything that the outside, reached
    /// from the frame's border, does not reach.
    static func filled(_ mask: [Bool], w: Int, h: Int) -> [Bool] {
        var outside = [Bool](repeating: false, count: w * h)
        var stack: [Int] = []
        func push(_ i: Int) {
            if !mask[i] && !outside[i] {
                outside[i] = true
                stack.append(i)
            }
        }
        for x in 0..<w { push(x); push((h - 1) * w + x) }
        for y in 0..<h { push(y * w); push(y * w + w - 1) }
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            if x > 0 { push(i - 1) }
            if x < w - 1 { push(i + 1) }
            if y > 0 { push(i - w) }
            if y < h - 1 { push(i + w) }
        }
        return outside.map { !$0 }
    }

    /// Morphological closing with a 3 x 3 square: bridges gaps of a pixel.
    static func close(_ mask: [Bool], w: Int, h: Int) -> [Bool] {
        func dilate(_ m: [Bool]) -> [Bool] {
            var out = m
            for y in 0..<h {
                for x in 0..<w where !m[y * w + x] {
                    search: for dy in -1...1 {
                        for dx in -1...1 {
                            let nx = x + dx, ny = y + dy
                            if nx >= 0, nx < w, ny >= 0, ny < h, m[ny * w + nx] { out[y * w + x] = true; break search }
                        }
                    }
                }
            }
            return out
        }
        let grown = dilate(mask)
        let inverted = dilate(grown.map { !$0 })
        return inverted.map { !$0 }
    }

    /// The edge through `points`: a consensus line, with a looser tolerance
    /// for a worn or bowed edge. It keeps the points, from which the crop
    /// takes the edge's outermost extent.
    static func fitEdge(_ points: [(Double, Double)], edge: SheetOutline.Edge, scale: Double) -> EdgeLine? {
        for tolerance in [1.5, 4, 8] {
            guard var line = fitLine(points, tolerance: tolerance * max(1, scale)) else { continue }
            line.points = points.map { SIMD2($0.0, $0.1) }
            return line
        }
        return nil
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
