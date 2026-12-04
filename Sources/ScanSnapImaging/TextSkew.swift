// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Text skew by the projection profile (Postl, 1986), in the form Leptonica
// uses: the angle that maximizes the sum of squared differences between
// adjacent row sums of the ink (Bloomberg, Kopec, and Dasari, "Measuring
// document image skew and orientation", SPIE Document Recognition II, 1995).

import Foundation
import ScanSnapCore

public enum TextSkew {
    /// The angle of the text lines in degrees, with the same sign as
    /// `SheetOutline.angle` (positive: falling to the right on screen), or
    /// nil when the region holds too little ink for a peak. Measured on
    /// `region` (fractions of the page), at half resolution on pages wider
    /// than 1600 pixels.
    ///
    /// Each ink pixel covers one row of height wherever its projection
    /// falls: the profile has four bins per row, a pixel is split between
    /// the two bins nearest to its projected position, and a running sum
    /// over four bins spreads it to its full height. Whole-row bins favor
    /// the angle 0, where every position falls on a bin and the profile is
    /// sharpest (a tilt of 0.1° read as 0); the footprint of one row is the
    /// same at every angle. Pixels count by how dark they are, so that the
    /// partial coverage at a stroke's edge carries the sub-pixel position.
    public static func angle(_ page: RasterPage, region: (x0: Double, y0: Double, x1: Double, y1: Double) = (0.08, 0.1, 0.92, 0.9),
                             range: Double = 1.5) -> Double? {
        measure(page, region: region, range: range)?.angle
    }

    /// A peak this much above the median score over the range is text
    /// lines; pictures, sideways text, and scattered marks score flat.
    public static let clearPeak = 1.5

    /// The angle, and how clear its peak is: the best score over the
    /// median score of the coarse search. Nil without enough ink.
    public static func measure(_ page: RasterPage, region: (x0: Double, y0: Double, x1: Double, y1: Double) = (0.08, 0.1, 0.92, 0.9),
                               range: Double = 1.5) -> (angle: Double, sharpness: Double)? {
        let image = Luminance(page)
        let x0 = Int(region.x0 * Double(image.width)), x1 = Int(region.x1 * Double(image.width))
        let y0 = Int(region.y0 * Double(image.height)), y1 = Int(region.y1 * Double(image.height))
        guard x1 - x0 > 64, y1 - y0 > 64 else { return nil }
        // Ink: darker than 70 percent of the paper level.
        var levels: [Double] = []
        for y in stride(from: y0, to: y1, by: 8) {
            for x in stride(from: x0, to: x1, by: 8) { levels.append(image[x, y]) }
        }
        levels.sort()
        let paper = levels[Int(0.9 * Double(levels.count))]
        let step = image.width > 1600 ? 2 : 1
        // Ink pixels, weighted by how dark they are, so that a pixel the
        // edge of a stroke only partly covers counts in part.
        var ink: [(Double, Double, Double)] = []
        for y in stride(from: y0, to: y1, by: step) {
            for x in stride(from: x0, to: x1, by: step) where image[x, y] < 0.9 * paper {
                let weight = min(1, (paper - image[x, y]) / (0.6 * paper))
                ink.append((Double(x - x0) / Double(step), Double(y - y0) / Double(step), weight))
            }
        }
        let area = Double((x1 - x0) / step) * Double((y1 - y0) / step)
        guard ink.reduce(0.0, { $0 + $1.2 }) > 0.005 * area else { return nil }
        let rows = (y1 - y0) / step, columns = Double((x1 - x0) / step)
        let pad = Int(columns * tan(range * .pi / 180)) + 2
        let bins = 4.0
        var profile = [Double](repeating: 0, count: Int(bins) * (rows + 2 * pad))

        func score(_ degrees: Double) -> Double {
            let t = tan(degrees * .pi / 180)
            for i in profile.indices { profile[i] = 0 }
            for (x, y, weight) in ink {
                // A fixed offset per column (golden-ratio sequence): at the
                // angle 0 all columns would otherwise land on the pixel grid
                // alike, which sharpens the profile beyond the text's own
                // structure and pulls the peak to 0.
                let offset = (x * 0.618_033_988_749_895).truncatingRemainder(dividingBy: 1)
                let position = (y - x * t + offset + Double(pad)) * bins
                let bin = Int(position.rounded(.down))
                let fraction = position - Double(bin)
                if bin >= 0 && bin + 1 < profile.count {
                    profile[bin] += weight * (1 - fraction)
                    profile[bin + 1] += weight * fraction
                }
            }
            // The running sum over one row, then the squared differences
            // between rows.
            let width = Int(bins)
            var smoothed = [Double](repeating: 0, count: profile.count)
            var running = 0.0
            for i in profile.indices {
                running += profile[i]
                if i >= width { running -= profile[i - width] }
                smoothed[i] = running
            }
            var sum = 0.0
            for i in width..<smoothed.count {
                let d = smoothed[i] - smoothed[i - width]
                sum += d * d
            }
            return sum
        }

        var best = 0.0, bestScore = -1.0
        var scores: [Double] = []
        for a in stride(from: -range, through: range, by: 0.05) {
            let s = score(a)
            scores.append(s)
            if s > bestScore { (best, bestScore) = (a, s) }
        }
        let median = scores.sorted()[scores.count / 2]
        let coarse = best
        for a in stride(from: coarse - 0.05, through: coarse + 0.05, by: 0.005) {
            let s = score(a)
            if s > bestScore { (best, bestScore) = (a, s) }
        }
        return (best, median > 0 ? bestScore / median : 0)
    }
}
