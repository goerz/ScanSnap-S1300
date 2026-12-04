// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Geometry on real scans. The raw pages are personal documents, so they stay
// outside the repository: SCANSNAP_FIXTURES names a folder of kept session
// folders (as in ~/Library/Caches/scansnap/sessions), and the tests do
// nothing without it. SCANSNAP_FIXTURE_OUT, when set, receives the output
// pages as PPM files for a look.

import Foundation
import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

// Empty, as `make test` passes it when FIXTURES is not set, means unset.
private let fixtures = ProcessInfo.processInfo.environment["SCANSNAP_FIXTURES"].flatMap { $0.isEmpty ? nil : $0 }
private let outputFolder = ProcessInfo.processInfo.environment["SCANSNAP_FIXTURE_OUT"].map { URL(filePath: $0) }

/// The shear constants of the first estimate, made before the grid
/// calibration (Calibration/grid) measured this unit's values.
private let provisional = GeometryCalibration(shearFront: 0.10, shearBack: -0.07)

private func sessions() throws -> [SessionRecord] {
    guard let fixtures else { return [] }
    let root = URL(filePath: fixtures)
    return try FileManager.default.contentsOfDirectory(atPath: root.path).sorted().compactMap { name in
        try? SessionRecord.read(root.appending(path: name))
    }
}

private func report(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

@Suite(.serialized, .enabled(if: fixtures != nil)) struct NativeGeometry {
    @Test func textIsLevelAndSidesAreVerticalAfterCorrection() throws {
        let settings = try defaultPage()
        var worstText = 0.0, worstSides = 0.0
        var uncorrectedText: [Double] = []
        for record in try sessions() {
            var fronts: [Int: SheetSize] = [:]
            for page in record.pages.sorted(by: { ($0.sheet, $0.side == .front ? 0 : 1) < ($1.sheet, $1.side == .front ? 0 : 1) }) {
                let raw = try RasterPage.readPPM(page.file, resolution: page.resolution)
                let name = "\(record.url.lastPathComponent)/\(page.file.lastPathComponent)"
                guard let outline = SheetDetector.detect(raw, side: page.side) else {
                    report("\(name): no backing visible")
                    continue
                }
                let started = Date()
                let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height,
                                                    side: page.side, settings: settings, resolution: page.resolution,
                                                    calibration: provisional, front: fronts[page.sheet])
                if page.side == .front { fronts[page.sheet] = geometry.sheetSize }
                let out = Resampler.resample(raw, geometry)
                let elapsed = Date().timeIntervalSince(started)
                let text = TextSkew.angle(out)

                // The same without the shear constants, for comparison.
                let plain = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height,
                                                 side: page.side, settings: settings, resolution: page.resolution,
                                                 calibration: .none, front: nil)
                if text != nil, let t = TextSkew.angle(Resampler.resample(raw, plain)) { uncorrectedText.append(t) }

                // Sides: deskew the whole frame and find the edges again.
                var uncropped = settings
                uncropped.crop = false
                let full = Resampler.resample(raw, GeometryPlanner.plan(
                    outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: page.side, settings: uncropped,
                    resolution: page.resolution, calibration: provisional))
                let again = SheetDetector.detect(full, side: page.side)
                let sides = [SheetOutline.Edge.left, .right].compactMap { again?.angle($0) }

                let angles = SheetOutline.Edge.allCases.compactMap { e in outline.angle(e).map { "\(e.rawValue) \(f($0))" } }
                report("\(name): \(angles.joined(separator: ", ")); θ \(f(geometry.angle)) from \(geometry.angleSource); "
                    + "\(geometry.width) x \(geometry.height)\(geometry.snapped.map { " (\($0))" } ?? ""), feed scale \(String(format: "%.4f", geometry.feedScale)); "
                    + "text after \(text.map(f) ?? "-"), sides after \(sides.map(f).joined(separator: " ")); \(String(format: "%.2f", elapsed)) s")
                if let text { worstText = max(worstText, abs(text)) }
                for s in sides { worstSides = max(worstSides, abs(s)) }
                if let outputFolder {
                    try writePPM(out, to: outputFolder.appending(path: "\(record.url.lastPathComponent)-\(page.file.lastPathComponent)"))
                }
            }
        }
        report("largest text angle after correction \(f(worstText)), largest side angle \(f(worstSides)); "
            + "without the shear constants the text was at most \(f(uncorrectedText.map(abs).max() ?? 0))")
        // The sides come out vertical to within the fit. The text keeps
        // what the print itself is turned on the paper (on these pages up to
        // about 0.1°, both ways) plus the error of the provisional shear
        // constants, so its bound is looser.
        #expect(worstText <= 0.15)
        #expect(worstSides <= 0.1)
    }

    /// Measurements of the recorded sessions: how straight the side edges are,
    /// the dark band at the front's leading edge, and the shadow lines.
    @Test func edgeMeasurements() throws {
        for record in try sessions() {
            for page in record.pages {
                let raw = try RasterPage.readPPM(page.file, resolution: page.resolution)
                let name = "\(record.url.lastPathComponent)/\(page.file.lastPathComponent)"
                guard let outline = SheetDetector.detect(raw, side: page.side) else { continue }
                let context = try #require(SheetDetector.context(raw, side: page.side))
                let image = Luminance(raw)
                var parts: [String] = []
                for edge in [SheetOutline.Edge.left, .right] {
                    let points = SheetDetector.edgePoints(context, edge: edge)
                    guard let line = outline.edges[edge] else { continue }
                    let residuals = points.map { ($0.0, $0.1 - line.value(at: $0.0)) }.filter { abs($0.1) < 15 }
                    // The bend: medians over 200-row stretches, so that single
                    // points (a fold crease at the edge) do not count.
                    var bends: [(Double, Double)] = []
                    for start in stride(from: 0, to: raw.height, by: 200) {
                        let here = residuals.filter { $0.0 >= Double(start) && $0.0 < Double(start + 200) }.map(\.1)
                        if here.count >= 5 { bends.append((Double(start + 100), median(here))) }
                    }
                    let bend = bends.max { abs($0.1) < abs($1.1) }!
                    let spike = residuals.map { abs($0.1) }.max()!
                    parts.append("\(edge.rawValue) edge: bend \(String(format: "%+.1f", bend.1)) px at \(Int(100 * bend.0 / Double(raw.height)))% down, "
                        + "single points up to \(String(format: "%.0f", spike)) px")
                    // Shadow: the darkest pixel within 10 px outside each edge
                    // point, and how far it lies from the edge point.
                    var gaps: [Double] = []
                    for (t, position) in points where abs(position - line.value(at: t)) < 3 {
                        let row = Int(t), column = Int(position)
                        var darkest = 255.0, at = 0
                        for k in 1...10 {
                            let x = edge == .left ? column - k : column + k
                            guard x >= 0 && x < raw.width else { break }
                            if image[x, row] < darkest { (darkest, at) = (image[x, row], k) }
                        }
                        gaps.append(Double(at))
                    }
                    gaps.sort()
                    parts.append("shadow \(Int(gaps[gaps.count / 2])) px outside")
                }
                if page.side == .front, let top = outline.edges[.top] {
                    // The leading-edge band: rows after the top edge whose
                    // median is more than 5 counts below the paper.
                    let x0 = raw.width / 3, x1 = 2 * raw.width / 3
                    let start = Int(top.value(at: Double(raw.width / 2)).rounded())
                    let reference = median((start + 200..<start + 300).map { y in median(stride(from: x0, to: x1, by: 4).map { image[$0, y] }) })
                    var extent = 0, deepest = 0.0
                    for y in start..<(start + 120) {
                        let level = median(stride(from: x0, to: x1, by: 4).map { image[$0, y] })
                        if reference - level > 5 { extent = y - start + 1 }
                        deepest = max(deepest, reference - level)
                    }
                    parts.append("leading band: \(extent) rows, \(Int(deepest)) counts below the paper at \(Int(reference))")
                }
                report("\(name): " + parts.joined(separator: "; "))
            }
        }
    }
}

func defaultPage() throws -> Settings.Page {
    try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings.page
}

private func f(_ degrees: Double) -> String { String(format: "%+.2f°", degrees) }

private func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
}

private func writePPM(_ page: RasterPage, to url: URL) throws {
    var data = Data("P\(page.kind == .rgb ? 6 : 5)\n\(page.width) \(page.height)\n255\n".utf8)
    data.append(contentsOf: page.pixels)
    try data.write(to: url)
}

/// The front's leading band (Docs/processing.md, "The edge bands"): how much
/// of each front the relative correction covers, what is left of the band
/// afterwards, and the mean band over all fronts with its sheet-to-sheet
/// scatter, which decides whether a fixed correction is worth storing.
@Suite(.serialized, .enabled(if: fixtures != nil)) struct NativeLeadingBand {
    /// Per column group and row from the top edge: the background level
    /// against the same columns 400 to 800 rows further down, as the 90th
    /// percentile of luminance.
    /// At the trailing end, rows count up from the bottom edge and the
    /// reference is 650 to 950 rows in.
    private func deficits(_ page: RasterPage, outline: SheetOutline, rows: [Int], groups: Int,
                          end: EdgeBand.End = .leading) -> [[Double]] {
        let image = Luminance(page)
        let top = outline.edges[end == .leading ? .top : .bottom]!
        let inward = end == .leading ? 1 : -1
        let mid = top.value(at: Double(page.width) / 2) + Double(inward) * 400
        let left = Int(outline.edges[.left]?.value(at: mid) ?? 0) + 60
        let right = Int(outline.edges[.right]?.value(at: mid) ?? Double(page.width)) - 60
        let width = (right - left) / groups
        return (0..<groups).map { g in
            let xs = Array(stride(from: left + g * width, to: left + (g + 1) * width, by: 1))
            func p90(_ k: Int, span: Int) -> Double {
                var values: [Double] = []
                for x in xs {
                    let edge = end == .leading ? Int(top.value(at: Double(x)).rounded(.up)) : Int(top.value(at: Double(x)).rounded(.down))
                    for dy in 0..<span {
                        let y = edge + inward * (k + dy)
                        if y >= 0 && y < page.height { values.append(image[x, y]) }
                    }
                }
                values.sort()
                return values[Int(0.9 * Double(values.count - 1))]
            }
            let reference = end == .leading ? p90(400, span: 400) : p90(650, span: 300)
            return rows.map { p90($0, span: 2) - reference }
        }
    }

    @Test func correctionAndScatter() throws {
        let rows = [0, 3, 6, 10, 15, 20, 30, 45, 60, 80, 100, 120, 140, 160, 200]
        let groups = 7
        var before: [[[Double]]] = []
        var estimates: [[[Double]]] = []
        func table(_ values: [[Double]]) -> String {
            rows.indices.map { r in
                String(format: "  +%3d |", rows[r]) + (0..<groups).map { String(format: " %+5.1f", values[$0][r]) }.joined()
            }.joined(separator: "\n")
        }
        for record in try sessions() {
            for page in record.pages where page.side == .front {
                let raw = try RasterPage.readPPM(page.file, resolution: page.resolution)
                guard let outline = SheetDetector.detect(raw, side: .front), outline.edges[.top] != nil else { continue }
                let name = "\(record.url.lastPathComponent)/\(page.file.lastPathComponent)"
                let started = Date()
                let (corrected, result) = EdgeBand.correct(raw, outline: outline)
                let elapsed = Date().timeIntervalSince(started)
                if let outputFolder {
                    // The top of the frame, raw and corrected.
                    let rows = min(raw.height, 700) * raw.width * raw.components
                    for (suffix, frame) in [("raw", raw), ("band", corrected)] {
                        try writePPM(RasterPage(kind: frame.kind, width: frame.width, height: min(frame.height, 700),
                                                resolution: frame.resolution, pixels: Array(frame.pixels[0..<rows])),
                                     to: outputFolder.appending(path: "\(record.url.lastPathComponent)-\(page.file.deletingPathExtension().lastPathComponent)-top-\(suffix).ppm"))
                    }
                }
                let ahead = deficits(raw, outline: outline, rows: rows, groups: groups)
                let after = deficits(corrected, outline: outline, rows: rows, groups: groups)
                before.append(ahead)
                // The method's own estimate, as counts on paper of 230:
                // 7 column groups, mean over the bands with gains.
                if result.method == .relative {
                    let per = max(1, result.gains.count / groups)
                    estimates.append((0..<groups).map { g in
                        let bands = result.gains[(g * per)..<min(result.gains.count, (g + 1) * per)].compactMap { $0 }
                        return rows.map { r in
                            guard r < result.depth, !bands.isEmpty else { return 0 }
                            return bands.reduce(0) { $0 - 230 * (1 - 1 / $1[r]) } / Double(bands.count)
                        }
                    })
                }
                let worst = after.flatMap { $0 }.map(abs).max()!
                let worstBefore = ahead.flatMap { $0 }.map(abs).max()!
                report("\(name): \(result.method.rawValue), guarded \(result.guarded), coverage \(String(format: "%.2f", result.coverage)), "
                    + "max gain \(String(format: "%.3f", result.maxGain)), largest deficit \(String(format: "%.1f", worstBefore)) "
                    + "-> \(String(format: "%.1f", worst)) counts, \(String(format: "%.2f", elapsed)) s")
                if ProcessInfo.processInfo.environment["SCANSNAP_BAND_TABLES"] != nil || name.contains("121546") {
                    report("coverage by band: " + result.gains.map { $0 == nil ? "." : "#" }.joined())
                    report("before, rows by column groups:\n" + table(ahead) + "\nafter:\n" + table(after))
                }
            }
        }
        for (label, set) in [("measured deficit", before), ("the correction's own estimate", estimates)] where set.count > 1 {
            let n = Double(set.count)
            let mean = (0..<groups).map { g in rows.indices.map { r in set.reduce(0) { $0 + $1[g][r] } / n } }
            let sd = (0..<groups).map { g in
                rows.indices.map { r in sqrt(set.reduce(0) { $0 + pow($1[g][r] - mean[g][r], 2) } / (n - 1)) }
            }
            report("\(label), mean band over \(set.count) fronts:\n" + table(mean)
                + "\nsheet-to-sheet standard deviation:\n" + table(sd))
        }
    }

    /// The back's trailing end: what is left of the light band, per back,
    /// and the mean before and after.
    @Test func trailingEnd() throws {
        let rows = [0, 3, 6, 10, 20, 40, 60, 80, 100, 120, 140, 160, 200, 250, 300, 350, 400, 450, 500, 550]
        let groups = 7
        func table(_ values: [[Double]]) -> String {
            rows.indices.map { r in
                String(format: "  -%3d |", rows[r]) + (0..<groups).map { String(format: " %+5.1f", values[$0][r]) }.joined()
            }.joined(separator: "\n")
        }
        var before: [[[Double]]] = [], after: [[[Double]]] = []
        for record in try sessions() {
            for page in record.pages where page.side == .back {
                let raw = try RasterPage.readPPM(page.file, resolution: page.resolution)
                guard let outline = SheetDetector.detect(raw, side: .back), outline.edges[.bottom] != nil else { continue }
                let name = "\(record.url.lastPathComponent)/\(page.file.lastPathComponent)"
                let started = Date()
                let (corrected, result) = EdgeBand.correct(raw, outline: outline, end: .trailing)
                let elapsed = Date().timeIntervalSince(started)
                let ahead = deficits(raw, outline: outline, rows: rows, groups: groups, end: .trailing)
                let left = deficits(corrected, outline: outline, rows: rows, groups: groups, end: .trailing)
                before.append(ahead)
                after.append(left)
                // Rows 0 to 3 hold the edge itself.
                let worst = left.flatMap { $0.dropFirst(2) }.map(abs).max()!
                let worstBefore = ahead.flatMap { $0.dropFirst(2) }.map(abs).max()!
                report("\(name): \(result.method.rawValue), guarded \(result.guarded), coverage \(String(format: "%.2f", result.coverage)), "
                    + "gain \(String(format: "%.3f", result.maxGain)), largest excess \(String(format: "%.1f", worstBefore)) "
                    + "-> \(String(format: "%.1f", worst)) counts, \(String(format: "%.2f", elapsed)) s")
                if ProcessInfo.processInfo.environment["SCANSNAP_BAND_TABLES"] != nil {
                    report("coverage by band: " + result.gains.map { $0 == nil ? "." : "#" }.joined())
                    report("before, rows from the bottom edge by column groups:\n" + table(ahead) + "\nafter:\n" + table(left))
                }
                #expect(result.method == .relative, "\(name)")
            }
        }
        for (label, set) in [("before", before), ("after", after)] where set.count > 1 {
            let n = Double(set.count)
            let mean = (0..<groups).map { g in rows.indices.map { r in set.reduce(0) { $0 + $1[g][r] } / n } }
            report("trailing end \(label), mean over \(set.count) backs:\n" + table(mean))
        }
    }
}
