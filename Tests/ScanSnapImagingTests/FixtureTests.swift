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

private let fixtures = ProcessInfo.processInfo.environment["SCANSNAP_FIXTURES"]
private let outputFolder = ProcessInfo.processInfo.environment["SCANSNAP_FIXTURE_OUT"].map { URL(filePath: $0) }

/// The provisional shear constants (lessons.md §8), until geometry.toml
/// holds this unit's measured values.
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

    /// The numbers the planner asked for: how straight the side edges are,
    /// the dark band at the front's leading edge, and the shadow lines.
    @Test func edgeMeasurements() throws {
        for record in try sessions() {
            for page in record.pages {
                let raw = try RasterPage.readPPM(page.file, resolution: page.resolution)
                let name = "\(record.url.lastPathComponent)/\(page.file.lastPathComponent)"
                guard let outline = SheetDetector.detect(raw, side: page.side) else { continue }
                let image = Luminance(raw)
                let margin = outline.paper - outline.backing
                var parts: [String] = []
                for edge in [SheetOutline.Edge.left, .right] {
                    let points = SheetDetector.edgePoints(image, edge: edge, backing: outline.backing, margin: margin)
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
