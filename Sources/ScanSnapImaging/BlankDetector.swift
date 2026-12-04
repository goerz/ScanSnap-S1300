// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Blank pages (Docs/processing.md, "Blank pages"). A page is blank when the
// ink it holds, counted as connected marks larger than specks and darker than
// 55 percent of the local paper, covers less than `page.blank_threshold` of
// the page inside an inset margin. On the back of a duplex sheet, marks that
// lie on the front's print, mirrored, are show-through and are not counted. A
// plain ink fraction is not enough: a back with strong show-through and a
// printed footer read 0.0007, under the old threshold of 0.0015, while the
// footer's print is far darker than the show-through. Holes (punched,
// stapled, torn) show the backing, at 0.64 to 0.66 of the paper on the back
// head and 0.75 to 0.77 on the front, inside a dark shadow rim; ink within a
// rim's width of such a region is not counted.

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

/// What black and white loses of a page: faint marks of its own that the
/// threshold left white.
public struct LostMarks: Sendable {
    /// Their area over the area inside the margin.
    public let fraction: Double
    public let marks: Int
    /// Faint marks left out as show-through from the other side.
    public let showThrough: Int
    /// Faint marks left out because the other side has them too, mirrored:
    /// a fold's crease, a stain through the paper.
    public var throughSheet = 0
    /// Faint marks left out as a crease: on a straight line across more
    /// than half the sheet, with a bright band along it.
    public var creases = 0
}

public enum BlankDetector {
    /// The margin left out on each side, in inches.
    static let inset = 0.3
    /// The paper's level is measured in blocks of this many pixels at 300
    /// dpi (5.4 mm), at every resolution the same size on paper.
    static let blockAt300 = 64

    static func block(_ resolution: Int) -> Int {
        max(16, Int((Double(blockAt300) * Double(resolution) / 300).rounded()))
    }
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
    /// Holes are looked for only where the backing is this much darker than
    /// the paper at most (0.65 to 0.76 on white paper): on blue or gray
    /// paper the backing cannot be told from the paper.
    static let maxHoleBacking = 0.85
    /// A hole's solid interior (after a 3 x 3 erosion) has at least and at
    /// most this many pixels at 300 dpi: from a staple hole to a punch
    /// hole of 10 mm.
    static let holeAt300 = 20...20_000
    /// Ink within this distance of a hole's interior is its shadow rim.
    static let rimAt300 = 8
    /// A hole has ink on at least this share of the pixels around it.
    static let rimShare = 0.1

    /// A lost mark is darker than this share of the local paper ...
    static let lostLevel = 0.88
    /// ... at least this many pixels at 300 dpi ...
    static let lostAt300 = 40.0
    /// ... and this far, at 300 dpi, from black in the binarized page, so
    /// that the grey rims of print are not counted.
    static let lostClearanceAt300 = 2
    /// Lost marks are strokes: paper lies within this distance, at 300 dpi.
    static let strokeAt300 = 7

    /// The largest luminance within `radius` (a square), per pixel of the
    /// inset frame: separably, each pass by van Herk and Gil-Werman's
    /// method, three comparisons per pixel whatever the radius.
    static func localMaximum(_ image: Luminance, x0: Int, y0: Int, w: Int, h: Int, radius: Int) -> [Double] {
        var rows = [Double](repeating: 0, count: w * h)
        var line = [Double](repeating: 0, count: w)
        for y in 0..<h {
            for x in 0..<w { line[x] = image[x0 + x, y0 + y] }
            let m = slidingMaximum(line, radius: radius)
            for x in 0..<w { rows[y * w + x] = m[x] }
        }
        var out = [Double](repeating: 0, count: w * h)
        var column = [Double](repeating: 0, count: h)
        for x in 0..<w {
            for y in 0..<h { column[y] = rows[y * w + x] }
            let m = slidingMaximum(column, radius: radius)
            for y in 0..<h { out[y * w + x] = m[y] }
        }
        return out
    }

    /// The maximum over `i - radius ... i + radius`, clipped to the array.
    static func slidingMaximum(_ values: [Double], radius: Int) -> [Double] {
        let n = values.count, k = 2 * radius + 1
        guard n > 0 else { return [] }
        // Prefix maxima within blocks of k from the left, suffix maxima
        // from the right; a window spans at most two blocks.
        var left = values, right = values
        for i in 1..<n where i % k != 0 { left[i] = max(left[i - 1], values[i]) }
        if n > 1 {
            for i in stride(from: n - 2, through: 0, by: -1) where (i + 1) % k != 0 { right[i] = max(right[i + 1], values[i]) }
        }
        return (0..<n).map { i in
            let a = max(0, i - radius), b = min(n - 1, i + radius)
            return max(right[a], left[b])
        }
    }

    /// How far the other side may be off, for lost marks, at 300 dpi: a
    /// fold shades the two sides up to 8 pixels apart.
    static let lostRegistrationAt300 = 8
    /// The other side deviates at a mark's mirrored position when its 3 x 3
    /// mean differs from its paper by this share, either way (a crease is
    /// dark on one side of the fold and bright on the other; the paper's
    /// noise in such a mean is about 0.005).
    static let deviation = 0.05
    /// A crease: faint pieces on a straight line (within `creaseBandAt300`
    /// of it, its slope at most `creaseSlope`) that span more than half the
    /// sheet, with paper brighter by `creaseBright` of the paper level in a
    /// band beside them (8 to 24 pixels off, against 40 to 80 pixels off).
    static let creaseBandAt300 = 6.0
    static let creaseSlope = 0.02
    static let creaseBright = 0.01

    /// The faint marks of `tones` that the black-and-white `mono` leaves
    /// out: connected, stroke-like (filling at most half their bounding
    /// box, or four times as long as wide), not holes, and not the print
    /// of `other`, the other side, showing through or marked there too, and
    /// not on a crease. `unflattened` is the page before its background was
    /// flattened, where a crease's bright band is not clipped.
    public static func lostMarks(tones: RasterPage, mono: RasterPage, other: RasterPage?, backing: Double?,
                                 unflattened: RasterPage? = nil) -> LostMarks {
        let none = LostMarks(fraction: 0, marks: 0, showThrough: 0)
        guard mono.kind == .mono, mono.width == tones.width, mono.height == tones.height else { return none }
        let image = Luminance(tones)
        let block = Self.block(tones.resolution)
        let margin = Int(inset * Double(tones.resolution))
        let x0 = margin, y0 = margin, w = image.width - 2 * margin, h = image.height - 2 * margin
        guard w > block, h > block else { return none }
        let scale = Double(tones.resolution) / 300
        let (paper, pagePaper) = paperLevels(image, x0: x0, y0: y0, w: w, h: h, block: block)
        let blocksX = (w + block - 1) / block
        let rowBytes = RasterPage.bytesPerRow(.mono, mono.width)
        var black = [Bool](repeating: false, count: w * h)
        var ink = [Bool](repeating: false, count: w * h)
        var faint = [Bool](repeating: false, count: w * h)
        // Faint against the brightest value within `strokeAt300`: a stroke
        // has paper that near, a broad soft band (a fold's crease, 2 to 3
        // mm wide) is measured against itself and drops out.
        let local = localMaximum(image, x0: x0, y0: y0, w: w, h: h,
                                 radius: max(1, Int((Double(strokeAt300) * scale).rounded())))
        for y in 0..<h {
            let row = (y / block) * blocksX
            for x in 0..<w {
                let sx = x0 + x, sy = y0 + y
                black[y * w + x] = mono.pixels[sy * rowBytes + sx / 8] & (0x80 >> UInt8(sx % 8)) == 0
                let v = image[sx, sy], p = paper[row + x / block]
                ink[y * w + x] = v < inkLevel * p
                faint[y * w + x] = v < lostLevel * min(p, local[y * w + x])
            }
        }
        let near = dilate(black, w: w, h: h, radius: max(1, Int((Double(lostClearanceAt300) * scale).rounded())))
        for i in 0..<(w * h) where near[i] { faint[i] = false }
        if let backing, backing <= maxHoleBacking {
            let holes = holeMask(image, ink: ink, x0: x0, y0: y0, w: w, h: h, level: backing * pagePaper,
                                 band: holeTolerance * pagePaper, scale: scale)
            if holes.count > 0 { for i in 0..<(w * h) where holes.mask[i] { faint[i] = false } }
        }
        // The other side, mirrored the way that fits, pixel by pixel: where
        // it has ink, and where it deviates from its paper (darker or
        // brighter), each widened by the registration tolerance.
        let radius = max(1, Int((Double(registrationAt300) * scale).rounded()))
        let slack = max(1, Int((Double(lostRegistrationAt300) * scale).rounded()))
        var front: MirroredSide?
        var otherInk: [Bool] = [], otherFaint: [Bool] = []
        if let other, other.width == tones.width, other.height == tones.height {
            let side = mirroredPrint(other, onto: faint, x0: x0, y0: y0, w: w, h: h, radius: radius)
            front = side
            otherInk = [Bool](repeating: false, count: w * h)
            otherFaint = [Bool](repeating: false, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    otherInk[i] = Double(side.relative[i]) < inkLevel
                    var sum: Float = 0, n: Float = 0
                    for dy in max(0, y - 1)...min(h - 1, y + 1) {
                        for dx in max(0, x - 1)...min(w - 1, x + 1) { sum += side.relative[dy * w + dx]; n += 1 }
                    }
                    otherFaint[i] = abs(Double(sum / n) - 1) > deviation
                }
            }
            otherInk = dilate(otherInk, w: w, h: h, radius: slack)
            otherFaint = dilate(otherFaint, w: w, h: h, radius: slack)
        }
        var throughSheet = 0
        var kept: [(pixels: [Int], minX: Int, maxX: Int, minY: Int, maxY: Int)] = []
        let minimum = Int((lostAt300 * scale * scale).rounded())
        var seen = [Bool](repeating: false, count: w * h)
        var stack: [Int] = [], component: [Int] = []
        var area = 0, marks = 0, showThrough = 0
        for start in 0..<(w * h) where faint[start] && !seen[start] {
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
                        if faint[j] && !seen[j] {
                            seen[j] = true
                            stack.append(j)
                        }
                    }
                }
            }
            guard component.count >= minimum else { continue }
            let bw = maxX - minX + 1, bh = maxY - minY + 1
            guard Double(component.count) <= 0.5 * Double(bw * bh) || max(bw, bh) >= 4 * min(bw, bh) else { continue }
            if let front {
                let n = Double(component.count)
                let onInk = Double(component.reduce(0) { $0 + (otherInk[$1] ? 1 : 0) })
                if onInk >= showThroughShare * n {
                    let mine = darkness(component.map { image[x0 + $0 % w, y0 + $0 / w] / paper[($0 / w / block) * blocksX + ($0 % w) / block] })
                    if mine <= showThroughRatio * front.darkness(component, w: w, radius: radius) {
                        showThrough += 1
                        continue
                    }
                }
                if Double(component.reduce(0) { $0 + (otherFaint[$1] ? 1 : 0) }) >= showThroughShare * n {
                    throughSheet += 1
                    continue
                }
            }
            kept.append((component, minX, maxX, minY, maxY))
        }
        let plain = unflattened.flatMap { $0.width == tones.width && $0.height == tones.height ? Luminance($0) : nil }
        let creases = creaseMarks(kept.map { ($0.minX, $0.maxX, $0.minY, $0.maxY) }, image: plain ?? image, x0: x0, y0: y0,
                                  w: w, h: h, scale: scale)
        for (index, mark) in kept.enumerated() where !creases.contains(index) {
            marks += 1
            area += mark.pixels.count
        }
        return LostMarks(fraction: Double(area) / Double(w * h), marks: marks, showThrough: showThrough,
                         throughSheet: throughSheet, creases: creases.count)
    }

    /// The marks (bounding boxes in the inset frame) that lie on a crease:
    /// elongated pieces on one straight line, along or across the page,
    /// that together span more than half of it, with a bright band beside
    /// the line. A ruled line has no bright band and stays.
    static func creaseMarks(_ boxes: [(minX: Int, maxX: Int, minY: Int, maxY: Int)], image: Luminance,
                            x0: Int, y0: Int, w: Int, h: Int, scale: Double) -> Set<Int> {
        var cleared = Set<Int>()
        for across in [true, false] {
            // In line coordinates: u along the line, v across it.
            let length = across ? w : h
            let candidates = boxes.indices.filter { i in
                let b = boxes[i]
                let bw = b.maxX - b.minX + 1, bh = b.maxY - b.minY + 1
                return across ? bw >= 3 * bh : bh >= 3 * bw
            }
            guard !candidates.isEmpty else { continue }
            func center(_ i: Int) -> (u: Double, v: Double, extent: (Double, Double)) {
                let b = boxes[i]
                return across
                    ? (Double(b.minX + b.maxX) / 2, Double(b.minY + b.maxY) / 2, (Double(b.minX), Double(b.maxX + 1)))
                    : (Double(b.minY + b.maxY) / 2, Double(b.minX + b.maxX) / 2, (Double(b.minY), Double(b.maxY + 1)))
            }
            let band = creaseBandAt300 * max(1, scale)
            let steps = 20
            var used = Set<Int>()
            while true {
                // The line through most of the remaining pieces' span.
                var best: (members: [Int], span: Double, slope: Double, offset: Double)?
                for seed in candidates where !used.contains(seed) {
                    let c = center(seed)
                    for k in -steps...steps {
                        let slope = creaseSlope * Double(k) / Double(steps)
                        let members = candidates.filter { i in
                            guard !used.contains(i) else { return false }
                            let p = center(i)
                            return abs(p.v - (c.v + slope * (p.u - c.u))) <= band
                        }
                        let low = members.map { center($0).extent.0 }.min()!, high = members.map { center($0).extent.1 }.max()!
                        if high - low > best?.span ?? 0 {
                            best = (members, high - low, slope, c.v - slope * c.u)
                        }
                    }
                }
                guard let line = best, line.span > 0.5 * Double(length) else { break }
                used.formUnion(line.members)
                if brightBeside(line.members.map { center($0).extent }, slope: line.slope, offset: line.offset,
                                across: across, image: image, x0: x0, y0: y0, w: w, h: h, scale: scale) {
                    cleared.formUnion(line.members)
                }
            }
        }
        return cleared
    }

    /// Whether the paper beside a line `v = offset + slope u` (over the
    /// pieces' extents) is brighter, on either side, than the paper further
    /// off, by `creaseBright` of that paper: medians, so that print nearby
    /// does not count.
    static func brightBeside(_ extents: [(Double, Double)], slope: Double, offset: Double, across: Bool,
                             image: Luminance, x0: Int, y0: Int, w: Int, h: Int, scale: Double) -> Bool {
        let s = max(1, scale)
        func strip(_ from: Double, _ to: Double) -> Double? {
            var values: [Double] = []
            for (a, b) in extents {
                var u = a
                while u < b {
                    let center = offset + slope * u
                    var d = from
                    while d < to {
                        let v = Int((center + d).rounded())
                        let x = across ? Int(u) : v, y = across ? v : Int(u)
                        if x >= 0, x < w, y >= 0, y < h { values.append(image[x0 + x, y0 + y]) }
                        d += 2
                    }
                    u += 2
                }
            }
            guard values.count > 20 else { return nil }
            values.sort()
            return values[values.count / 2]
        }
        for sign in [1.0, -1.0] {
            let near = sign > 0 ? strip(8 * s, 24 * s) : strip(-24 * s, -8 * s)
            let far = sign > 0 ? strip(40 * s, 80 * s) : strip(-80 * s, -40 * s)
            if let near, let far, near - far >= creaseBright * far { return true }
        }
        return false
    }

    /// The fraction of counted ink, for a page on its own.
    public static func inkFraction(_ page: RasterPage) -> Double { measure(page).fraction }

    /// Measures the ink of `page`; `other` is the other side of the same
    /// sheet, processed, for the show-through test.
    ///
    /// `backing` is the backing's level relative to the paper on the head
    /// that scanned `page`, for finding holes.
    public static func measure(_ page: RasterPage, other: RasterPage? = nil, backing: Double? = nil) -> InkMeasure {
        let image = Luminance(page)
        let block = Self.block(page.resolution)
        let margin = Int(inset * Double(page.resolution))
        let x0 = margin, x1 = image.width - margin, y0 = margin, y1 = image.height - margin
        let empty = InkMeasure(fraction: 0, marks: 0, showThrough: 0, faint: 0)
        guard x1 - x0 > block, y1 - y0 > block else { return empty }
        let w = x1 - x0, h = y1 - y0

        let (paper, pagePaper) = paperLevels(image, x0: x0, y0: y0, w: w, h: h, block: block)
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
        if let backing, backing <= maxHoleBacking {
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
    static func paperLevels(_ image: Luminance, x0: Int, y0: Int, w: Int, h: Int, block: Int) -> (levels: [Double], page: Double) {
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

    /// The other side, mirrored onto this page, in its inset frame.
    struct MirroredSide {
        /// Its print (darker than 85 percent of its paper), widened by the
        /// registration tolerance.
        let mask: [Bool]
        /// Its luminance over its paper level, per pixel.
        let relative: [Float]
        let w: Int, h: Int

        /// How dark its print is behind a mark of this page (pixel indices
        /// in the inset frame), within `radius`.
        func darkness(_ component: [Int], w: Int, radius: Int) -> Double {
            var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
            for i in component {
                minX = min(minX, i % w); maxX = max(maxX, i % w)
                minY = min(minY, i / w); maxY = max(maxY, i / w)
            }
            var values: [Double] = []
            for y in max(0, minY - radius)...min(h - 1, maxY + radius) {
                for x in max(0, minX - radius)...min(w - 1, maxX + radius) { values.append(Double(relative[y * w + x])) }
            }
            return values.isEmpty ? 0 : BlankDetector.darkness(values)
        }
    }

    /// The other side, mirrored left to right (a sheet turned over about
    /// its long side) or top to bottom (about its short side), whichever
    /// puts more of its print on this page's faint pixels.
    static func mirroredPrint(_ other: RasterPage, onto faint: [Bool], x0: Int, y0: Int, w: Int, h: Int,
                              radius: Int) -> MirroredSide {
        let image = Luminance(other)
        let W = other.width, H = other.height
        let block = Self.block(other.resolution)
        let paper = paperLevels(image, x0: 0, y0: 0, w: W, h: H, block: block).levels
        let blocksX = (W + block - 1) / block
        var relative = [Float](repeating: 1, count: W * H)
        for y in 0..<H {
            let row = (y / block) * blocksX
            for x in 0..<W { relative[y * W + x] = Float(image[x, y] / paper[row + x / block]) }
        }
        let limit = Float(faintLevel)
        func source(_ leftRight: Bool, _ x: Int, _ y: Int) -> Int {
            leftRight ? (y0 + y) * W + (W - 1 - (x0 + x)) : (H - 1 - (y0 + y)) * W + (x0 + x)
        }
        var overlaps = [0, 0]
        for (k, leftRight) in [true, false].enumerated() {
            var overlap = 0
            for y in 0..<h {
                for x in 0..<w where faint[y * w + x] && relative[source(leftRight, x, y)] < limit { overlap += 1 }
            }
            overlaps[k] = overlap
        }
        let leftRight = overlaps[0] >= overlaps[1]
        var mirrored = [Float](repeating: 1, count: w * h)
        var mask = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let v = relative[source(leftRight, x, y)]
                mirrored[y * w + x] = v
                mask[y * w + x] = v < limit
            }
        }
        return MirroredSide(mask: dilate(mask, w: w, h: h, radius: radius), relative: mirrored, w: w, h: h)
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
    /// stay on odd pages, except a blank last page, which goes. The same
    /// holds for the fronts (a stack loaded the wrong way up). A sheet blank
    /// on both sides keeps one face. With one side scanned, "auto" keeps
    /// everything.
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
            guard blanks > 0, let last = pages.indices.last else { return ([], nil) }
            let content = backs.first { !pages[$0].blank }.map { pages[$0].sheet }!
            let dropLast = pages[last].blank
            let kept = blanks - (dropLast ? 1 : 0)
            return (dropLast ? [last] : [], "double-sided (back of sheet \(content) has content): kept \(count(kept, "blank page"))"
                + (dropLast ? ", dropped the blank last page" : ""))
        }
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}
