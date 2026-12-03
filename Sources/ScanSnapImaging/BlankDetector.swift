// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Blank pages (processing.md §11). A page is blank when the ink it holds,
// counted as connected marks larger than specks and darker than 55 percent
// of the local paper, covers less than `page.blank_threshold` of the page
// inside an inset margin. On the back of a duplex sheet, marks that lie on
// the front's print, mirrored, are show-through and are not counted. A
// plain ink fraction is not enough: a back with strong show-through and a
// printed footer read 0.0007, under the old threshold of 0.0015, while the
// footer's print is far darker than the show-through. Holes (punched,
// stapled, torn) show the backing, at 0.64 to 0.66 of the paper on the
// back head and 0.75 to 0.77 on the front, inside a dark shadow rim; ink
// within a rim's width of such a region is not counted.

import ScanSnapCore

/// What a page holds, for the blank test.
public struct InkMeasure: Sendable, Equatable {
    /// The area of the counted marks over the area inside the margin.
    public let fraction: Double
    /// The number of counted marks.
    public let marks: Int
    /// Marks left out as show-through from the other side.
    public let showThrough: Int
    /// Holes found (regions at the backing level), whose rims are not ink.
    public let holes: Int
    /// The share of pixels inside the margin darker than 85 percent of the
    /// paper that are not counted marks: faint print, show-through, pencil.
    public let faint: Double

    public init(fraction: Double, marks: Int, showThrough: Int, holes: Int = 0, faint: Double) {
        self.fraction = fraction
        self.marks = marks
        self.showThrough = showThrough
        self.holes = holes
        self.faint = faint
    }

    /// The share of faint pixels on a truly empty sheet stays below this.
    public static let faintFloor = 0.0005
}

public enum BlankDetector {
    /// The margin left out on each side, in inches.
    static let inset = 0.3
    static let block = 64
    /// Ink is darker than this share of the local paper.
    static let inkLevel = 0.55
    static let faintLevel = 0.85
    /// Marks smaller than this many pixels at 300 dpi are specks (a period
    /// in 10 pt type is about 15).
    static let speckAt300 = 12.0
    /// A mark whose pixels lie on the mirrored front's print to this share
    /// is show-through.
    static let showThroughShare = 0.6
    /// ... and is at most this dark relative to the front's print.
    static let showThroughRatio = 0.6
    /// How far the mirrored front may be off, at 300 dpi.
    static let registrationAt300 = 6
    /// A pixel is at the backing level within this share of the paper
    /// (the backing scatters by 0.007, flattening adds a few percent).
    static let holeTolerance = 0.05
    /// A hole's solid interior (after a 3 x 3 erosion) has at least and at
    /// most this many pixels at 300 dpi: from a staple hole to a punch
    /// hole of 10 mm.
    static let holeAt300 = 20...20_000
    /// Ink within this distance of a hole's interior is its shadow rim.
    static let rimAt300 = 8
    /// A hole has ink on at least this share of the pixels around it.
    static let rimShare = 0.1

    /// The fraction of counted ink, for a page on its own.
    public static func inkFraction(_ page: RasterPage) -> Double { measure(page).fraction }

    /// Measures the ink of `page`; `other` is the other side of the same
    /// sheet, processed, for the show-through test.
    ///
    /// `backing` is the backing's level relative to the paper on the head
    /// that scanned `page`, for finding holes.
    public static func measure(_ page: RasterPage, other: RasterPage? = nil, backing: Double? = nil) -> InkMeasure {
        let image = Luminance(page)
        let margin = Int(inset * Double(page.resolution))
        let x0 = margin, x1 = image.width - margin, y0 = margin, y1 = image.height - margin
        let empty = InkMeasure(fraction: 0, marks: 0, showThrough: 0, faint: 0)
        guard x1 - x0 > block, y1 - y0 > block else { return empty }
        let w = x1 - x0, h = y1 - y0

        let (paper, pagePaper) = paperLevels(image, x0: x0, y0: y0, w: w, h: h)
        let blocksX = (w + block - 1) / block
        var ink = [Bool](repeating: false, count: w * h)
        var faintMask = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let row = (y / block) * blocksX
            for x in 0..<w {
                let v = image[x0 + x, y0 + y], p = paper[row + x / block]
                ink[y * w + x] = v < inkLevel * p
                faintMask[y * w + x] = v < faintLevel * p
            }
        }

        let scale = Double(page.resolution) / 300
        var holes = 0
        if let backing {
            let found = holeMask(image, ink: ink, x0: x0, y0: y0, w: w, h: h, level: backing * pagePaper,
                                 band: holeTolerance * pagePaper, scale: scale)
            holes = found.count
            if holes > 0 {
                for i in 0..<(w * h) where found.mask[i] {
                    ink[i] = false
                    faintMask[i] = false
                }
            }
        }

        // The other side's print, mirrored the way that fits this page, and
        // widened by the registration tolerance.
        let radius = max(1, Int((Double(registrationAt300) * scale).rounded()))
        var front: MirroredSide?
        if let other, other.width == page.width, other.height == page.height {
            front = mirroredPrint(other, onto: faintMask, x0: x0, y0: y0, w: w, h: h, radius: radius)
        }

        // Connected marks (8-connected).
        let minimum = Int((speckAt300 * scale * scale).rounded())
        var seen = [Bool](repeating: false, count: w * h)
        var counted = [Bool](repeating: false, count: w * h)
        var area = 0, marks = 0, showThrough = 0
        var stack: [Int] = []
        var component: [Int] = []
        for start in 0..<(w * h) where ink[start] && !seen[start] {
            component.removeAll(keepingCapacity: true)
            stack.append(start)
            seen[start] = true
            while let i = stack.popLast() {
                component.append(i)
                let x = i % w, y = i / w
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let j = ny * w + nx
                        if ink[j] && !seen[j] {
                            seen[j] = true
                            stack.append(j)
                        }
                    }
                }
            }
            guard component.count >= minimum else { continue }
            if let front {
                let onFront = component.reduce(0) { $0 + (front.mask[$1] ? 1 : 0) }
                if Double(onFront) >= showThroughShare * Double(component.count) {
                    // Show-through is the front's print seen through the
                    // paper, so it is much fainter than that print; print
                    // on the back that lines up with print on the front is
                    // as dark as the front's.
                    let back = darkness(component.map { image[x0 + $0 % w, y0 + $0 / w] / paper[($0 / w / block) * blocksX + ($0 % w) / block] })
                    let behind = front.darkness(component, w: w, radius: radius)
                    if back <= showThroughRatio * behind {
                        showThrough += 1
                        continue
                    }
                }
            }
            marks += 1
            area += component.count
            for i in component { counted[i] = true }
        }
        var faint = 0
        for i in 0..<(w * h) where faintMask[i] && !counted[i] { faint += 1 }
        return InkMeasure(fraction: Double(area) / Double(w * h), marks: marks, showThrough: showThrough,
                          holes: holes, faint: Double(faint) / Double(w * h))
    }

    /// The holes of the page: solid regions at the backing `level` of a
    /// hole's size and shape, widened by the rim. In the inset frame.
    static func holeMask(_ image: Luminance, ink: [Bool], x0: Int, y0: Int, w: Int, h: Int, level: Double, band: Double,
                         scale: Double) -> (mask: [Bool], count: Int) {
        var atBacking = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w { atBacking[y * w + x] = abs(image[x0 + x, y0 + y] - level) <= band }
        }
        // A 3 x 3 erosion: the anti-aliased contours of print pass through
        // the backing level but are no more than two pixels wide.
        let notBacking = atBacking.map { !$0 }
        let core = dilate(notBacking, w: w, h: h, radius: 1).map { !$0 }
        let sizes = (Double(holeAt300.lowerBound) * scale * scale)...(Double(holeAt300.upperBound) * scale * scale)
        var keep = [Bool](repeating: false, count: w * h)
        var seen = [Bool](repeating: false, count: w * h)
        var stack: [Int] = [], region: [Int] = []
        var count = 0
        let rim = max(1, Int((Double(rimAt300) * scale).rounded()))
        var mark = [Int32](repeating: 0, count: w * h)
        var stamp: Int32 = 0
        for start in 0..<(w * h) where core[start] && !seen[start] {
            region.removeAll(keepingCapacity: true)
            stack.append(start)
            seen[start] = true
            var minX = w, maxX = 0, minY = h, maxY = 0
            while let i = stack.popLast() {
                region.append(i)
                let x = i % w, y = i / w
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                    let j = ny * w + nx
                    if core[j] && !seen[j] {
                        seen[j] = true
                        stack.append(j)
                    }
                }
            }
            // Round or slotted, and mostly filled: a gray box of the same
            // level is larger, and print in it leaves it ragged.
            let bw = Double(maxX - minX + 1), bh = Double(maxY - minY + 1)
            guard sizes.contains(Double(region.count)), max(bw, bh) <= 3 * min(bw, bh),
                  Double(region.count) >= 0.5 * bw * bh else { continue }
            // A hole has a shadow rim: ink around it, if only on one side.
            // A fold's crease reads at the backing level too, without one.
            var ringInk = 0, ring = 0
            for y in max(0, minY - rim)...min(h - 1, maxY + rim) {
                for x in max(0, minX - rim)...min(w - 1, maxX + rim) where !atBacking[y * w + x] {
                    ring += 1
                    if ink[y * w + x] { ringInk += 1 }
                }
            }
            guard ring > 0, Double(ringInk) >= rimShare * Double(ring) else { continue }
            // A hole's backing is closed in by its rim and the paper, while
            // a crease is a band across the sheet: the region at the backing
            // level, unthinned, stays near the hole's interior.
            let reach = rim + 2
            let limit = (minX - reach, maxX + reach, minY - reach, maxY + reach)
            stamp += 1
            var bounded = true
            stack.append(region[0])
            mark[region[0]] = stamp
            while bounded, let i = stack.popLast() {
                let x = i % w, y = i / w
                if x < limit.0 || x > limit.1 || y < limit.2 || y > limit.3 { bounded = false }
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let j = ny * w + nx
                        if atBacking[j] && mark[j] != stamp {
                            mark[j] = stamp
                            stack.append(j)
                        }
                    }
                }
            }
            stack.removeAll(keepingCapacity: true)
            guard bounded else { continue }
            count += 1
            for i in region { keep[i] = true }
        }
        guard count > 0 else { return (keep, 0) }
        return (dilate(keep, w: w, h: h, radius: rim), count)
    }

    /// The paper level per block: the 90th percentile of a sample, but no
    /// lower than 75 percent of the page's paper, so that a large dark area
    /// still counts as ink.
    static func paperLevels(_ image: Luminance, x0: Int, y0: Int, w: Int, h: Int) -> (levels: [Double], page: Double) {
        let blocksX = (w + block - 1) / block, blocksY = (h + block - 1) / block
        var paper = [Double](repeating: 0, count: blocksX * blocksY)
        var values: [Double] = []
        for by in 0..<blocksY {
            for bx in 0..<blocksX {
                values.removeAll(keepingCapacity: true)
                for y in stride(from: y0 + by * block, to: min(y0 + h, y0 + (by + 1) * block), by: 4) {
                    for x in stride(from: x0 + bx * block, to: min(x0 + w, x0 + (bx + 1) * block), by: 4) {
                        values.append(image[x, y])
                    }
                }
                values.sort()
                paper[by * blocksX + bx] = values[Int(0.9 * Double(values.count - 1))]
            }
        }
        let page = paper.sorted()[paper.count / 2]
        return (paper.map { max($0, 0.75 * page) }, page)
    }

    /// How dark a mark is: one minus its 5th percentile relative to paper.
    static func darkness(_ relative: [Double]) -> Double {
        let sorted = relative.sorted()
        return 1 - sorted[Int(0.05 * Double(sorted.count - 1))]
    }

    /// The other side, mirrored onto this page.
    struct MirroredSide {
        /// Its print (darker than 85 percent of its paper), widened by the
        /// registration tolerance, in the inset frame of this page.
        let mask: [Bool]
        let image: Luminance
        let paper: [Double]
        let blocksX: Int
        let x0: Int, y0: Int
        let mirror: @Sendable (Int, Int) -> (Int, Int)

        /// How dark its print is behind a mark of this page (pixel indices
        /// in the inset frame of width `w`), within `radius`.
        func darkness(_ component: [Int], w: Int, radius: Int) -> Double {
            var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
            for i in component {
                minX = min(minX, i % w); maxX = max(maxX, i % w)
                minY = min(minY, i / w); maxY = max(maxY, i / w)
            }
            var relative: [Double] = []
            for y in (minY - radius)...(maxY + radius) {
                for x in (minX - radius)...(maxX + radius) {
                    let (sx, sy) = mirror(x0 + x, y0 + y)
                    guard sx >= 0, sx < image.width, sy >= 0, sy < image.height else { continue }
                    relative.append(image[sx, sy] / paper[(sy / BlankDetector.block) * blocksX + sx / BlankDetector.block])
                }
            }
            return relative.isEmpty ? 0 : BlankDetector.darkness(relative)
        }
    }

    /// The other side's print, mirrored left to right or top to bottom,
    /// whichever overlaps this page's faint pixels more.
    static func mirroredPrint(_ other: RasterPage, onto faint: [Bool], x0: Int, y0: Int, w: Int, h: Int,
                              radius: Int) -> MirroredSide {
        let image = Luminance(other)
        let paper = paperLevels(image, x0: 0, y0: 0, w: other.width, h: other.height).levels
        let blocksX = (other.width + block - 1) / block
        func dark(_ x: Int, _ y: Int) -> Bool {
            image[x, y] < faintLevel * paper[(y / block) * blocksX + x / block]
        }
        // Mirror left to right (a sheet turned over about its long side) or
        // top to bottom (about its short side).
        let width = other.width, height = other.height
        let mirrors: [@Sendable (Int, Int) -> (Int, Int)] = [
            { x, y in (width - 1 - x, y) },
            { x, y in (x, height - 1 - y) },
        ]
        var best: [Bool] = []
        var bestMirror = mirrors[0]
        var bestOverlap = -1
        for mirror in mirrors {
            var mask = [Bool](repeating: false, count: w * h)
            var overlap = 0
            for y in 0..<h {
                for x in 0..<w {
                    let (sx, sy) = mirror(x0 + x, y0 + y)
                    if dark(sx, sy) {
                        mask[y * w + x] = true
                        if faint[y * w + x] { overlap += 1 }
                    }
                }
            }
            if overlap > bestOverlap {
                (best, bestMirror, bestOverlap) = (mask, mirror, overlap)
            }
        }
        return MirroredSide(mask: dilate(best, w: w, h: h, radius: radius), image: image, paper: paper,
                            blocksX: blocksX, x0: x0, y0: y0, mirror: bestMirror)
    }

    /// Binary dilation with a square, separably.
    static func dilate(_ mask: [Bool], w: Int, h: Int, radius: Int) -> [Bool] {
        var rows = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            // A running window over each row.
            var count = 0
            for x in 0..<min(w, radius) where mask[y * w + x] { count += 1 }
            for x in 0..<w {
                if x + radius < w, mask[y * w + x + radius] { count += 1 }
                if x - radius - 1 >= 0, mask[y * w + x - radius - 1] { count -= 1 }
                rows[y * w + x] = count > 0
            }
        }
        var out = [Bool](repeating: false, count: w * h)
        for x in 0..<w {
            var count = 0
            for y in 0..<min(h, radius) where rows[y * w + x] { count += 1 }
            for y in 0..<h {
                if y + radius < h, rows[(y + radius) * w + x] { count += 1 }
                if y - radius - 1 >= 0, rows[(y - radius - 1) * w + x] { count -= 1 }
                out[y * w + x] = count > 0
            }
        }
        return out
    }
}

/// Which blank pages leave the document (`page.blank`), decided once for the
/// whole session when it is saved.
public enum BlankDecision {
    public struct Page: Sendable {
        public let sheet: Int
        public let side: Side
        public let blank: Bool
        /// For a blank page with faint marks: their share of the page.
        public let faint: Double?

        public init(sheet: Int, side: Side, blank: Bool, faint: Double? = nil) {
            self.sheet = sheet
            self.side = side
            self.blank = blank
            self.faint = faint
        }
    }

    /// The pages to leave out (indices into `pages`), and what to report.
    ///
    /// "auto" looks at each face across the session: when every back is
    /// blank the stack was single-sided and the backs go; when any back has
    /// content every page stays, blank backs included, so that the fronts
    /// stay on odd pages. The same holds for the fronts (a stack loaded the
    /// wrong way up). A sheet blank on both sides keeps one face. With one
    /// side scanned, "auto" keeps everything.
    /// One line for every dropped page that held faint marks, so that a
    /// wrong verdict can be noticed and undone with --reprocess.
    public static func faintDrops(_ pages: [Page], drop: Set<Int>) -> [String] {
        drop.sorted().compactMap { i in
            pages[i].faint.map {
                String(format: "dropped the %@ of sheet %d as blank, but it holds faint marks (%.4f of the page)",
                       pages[i].side.rawValue, pages[i].sheet, $0)
            }
        }
    }

    public static func decide(_ pages: [Page], mode: Settings.Blank, sides: Settings.Sides) -> (drop: Set<Int>, report: String?) {
        switch mode {
        case .keep:
            return ([], nil)
        case .drop:
            let drop = Set(pages.indices.filter { pages[$0].blank })
            let report = drop.isEmpty ? nil
                : "left out \(count(drop.count, "blank page")): " + drop.sorted().map { "sheet \(pages[$0].sheet) \(pages[$0].side.rawValue)" }.joined(separator: ", ")
            return (drop, report)
        case .auto:
            guard sides == .duplex else { return ([], nil) }
            func faces(_ side: Side) -> [Int] { pages.indices.filter { pages[$0].side == side } }
            let backs = faces(.back), fronts = faces(.front)
            guard !backs.isEmpty, !fronts.isEmpty else { return ([], nil) }
            if backs.allSatisfy({ pages[$0].blank }) {
                // Single-sided. A sheet blank on both sides keeps its front.
                return (Set(backs), "single-sided: dropped \(count(backs.count, "blank back"))")
            }
            if fronts.allSatisfy({ pages[$0].blank }) {
                // Every sheet keeps its back, blank or not.
                return (Set(fronts), "single-sided, loaded the other way up: dropped \(count(fronts.count, "blank front"))")
            }
            let blanks = pages.filter(\.blank).count
            guard blanks > 0 else { return ([], nil) }
            let content = backs.first { !pages[$0].blank }.map { pages[$0].sheet }!
            return ([], "double-sided (back of sheet \(content) has content): kept \(count(blanks, "blank page"))")
        }
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}
