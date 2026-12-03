// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Blank pages (processing.md §11): a page is blank when its ink fraction,
// measured inside an inset margin at full resolution, is below
// `page.blank_threshold`. Ink is what is darker than 65 percent of the
// local paper level (the stopgap's threshold of 165 on paper at 255),
// with the paper level estimated per block so that uneven paper is not
// counted. Specks (an ink pixel with fewer than two ink neighbors) are not
// counted either.

import ScanSnapCore

public enum BlankDetector {
    /// The margin left out on each side, in inches.
    static let inset = 0.3
    static let block = 64

    /// The fraction of ink pixels inside the margin.
    public static func inkFraction(_ page: RasterPage) -> Double {
        let image = Luminance(page)
        let margin = Int(inset * Double(page.resolution))
        let x0 = margin, x1 = image.width - margin, y0 = margin, y1 = image.height - margin
        guard x1 - x0 > block, y1 - y0 > block else { return 0 }

        // The paper level per block: the 90th percentile of a sample.
        let blocksX = (x1 - x0 + block - 1) / block, blocksY = (y1 - y0 + block - 1) / block
        var paper = [Double](repeating: 0, count: blocksX * blocksY)
        for by in 0..<blocksY {
            for bx in 0..<blocksX {
                var values: [Double] = []
                for y in stride(from: y0 + by * block, to: min(y1, y0 + (by + 1) * block), by: 4) {
                    for x in stride(from: x0 + bx * block, to: min(x1, x0 + (bx + 1) * block), by: 4) {
                        values.append(image[x, y])
                    }
                }
                values.sort()
                paper[by * blocksX + bx] = values[Int(0.9 * Double(values.count - 1))]
            }
        }

        let w = x1 - x0, h = y1 - y0
        var ink = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let level = (y / block) * blocksX
            for x in 0..<w {
                ink[y * w + x] = image[x0 + x, y0 + y] < 0.65 * paper[level + x / block]
            }
        }
        var count = 0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) where ink[y * w + x] {
                let neighbors = (ink[y * w + x - 1] ? 1 : 0) + (ink[y * w + x + 1] ? 1 : 0)
                    + (ink[(y - 1) * w + x] ? 1 : 0) + (ink[(y + 1) * w + x] ? 1 : 0)
                if neighbors >= 2 { count += 1 }
            }
        }
        return Double(count) / Double(w * h)
    }
}

/// Which blank pages leave the document (`page.blank`), decided once for the
/// whole session when it is saved.
public enum BlankDecision {
    public struct Page: Sendable {
        public let sheet: Int
        public let side: Side
        public let blank: Bool

        public init(sheet: Int, side: Side, blank: Bool) {
            self.sheet = sheet
            self.side = side
            self.blank = blank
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
