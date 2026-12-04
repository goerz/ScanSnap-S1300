// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The dewarp on real scans, gated like FixtureTests: SCANSNAP_FIXTURES names
// a folder of kept session folders, and nothing runs without it. The pages
// are personal documents; only numbers are printed, per session and sheet.

import Foundation
import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

// Empty, as `make test` passes it when FIXTURES is not set, means unset.
private let fixtures = ProcessInfo.processInfo.environment["SCANSNAP_FIXTURES"].flatMap { $0.isEmpty ? nil : $0 }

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

/// The residual bend of each side edge of `page` (a whole frame, deskewed):
/// the largest departure of the edge from its straight line, as means over
/// stretches of `stretchMM` without the outermost fifth of the points at
/// either end (a speck, a fold at the edge). Nil for an edge not found.
func residualBend(_ page: RasterPage, side: Side, stretchMM: Double = 8.5) -> [SheetOutline.Edge: Double] {
    guard let outline = SheetDetector.detect(page, side: side, traceSides: true) else { return [:] }
    var bends: [SheetOutline.Edge: Double] = [:]
    for edge in [SheetOutline.Edge.left, .right] {
        guard let points = outline.traces[edge], points.count >= 20,
              let line = SheetDetector.fitLine(points.map { ($0.x, $0.y) }, tolerance: 1.5 * max(1, Double(page.resolution) / 300))
        else { continue }
        let stretch = stretchMM / 25.4 * Double(page.resolution)
        var worst = 0.0
        var start = points.map(\.x).min()!
        let end = points.map(\.x).max()!
        while start < end {
            let here = points.filter { $0.x >= start && $0.x < start + stretch }.map { $0.y - line.value(at: $0.x) }.sorted()
            if here.count >= 5 {
                let kept = here.dropFirst(here.count / 5).dropLast(here.count / 5)
                worst = max(worst, abs(kept.reduce(0, +) / Double(kept.count)))
            }
            start += stretch
        }
        bends[edge] = worst
    }
    return bends
}

@Suite(.serialized, .enabled(if: fixtures != nil)) struct NativeDewarp {
    let calibration = GeometryCalibration(shearFront: 0.10, shearBack: -0.07)

    /// The whole frame deskewed, so that the edges can be traced again.
    func uncropped(dewarp: Bool) throws -> Settings.Page {
        var page = try defaultPage()
        page.crop = false
        page.rotate = .degrees(0)
        page.rotateBack = .degrees(0)
        page.dewarp = dewarp
        return page
    }

    /// Per side of each sheet: the bend of the side edges before and after
    /// the dewarp, what the dewarp decided, and its cost.
    @Test func bendBeforeAndAfter() throws {
        let (plainSettings, dewarpSettings) = (try uncropped(dewarp: false), try uncropped(dewarp: true))
        var worstBefore = 0.0, worstAfter = 0.0, worstIncrease = 0.0
        var outcomes: [Dewarp.Result.Outcome: Int] = [:]
        for record in try sessions() {
            for entry in record.pages.sorted(by: { ($0.sheet, $0.side == .front ? 0 : 1) < ($1.sheet, $1.side == .front ? 0 : 1) }) {
                let raw = try RasterPage.readPPM(entry.file, resolution: entry.resolution)
                let name = "\(record.url.lastPathComponent) sheet \(entry.sheet) \(entry.side)"
                var started = Date()
                _ = SheetDetector.detect(raw, side: entry.side)
                let detectPlain = Date().timeIntervalSince(started)
                started = Date()
                guard let outline = SheetDetector.detect(raw, side: entry.side, traceSides: true) else {
                    report("\(name): no outline")
                    continue
                }
                let detectTraced = Date().timeIntervalSince(started)
                func plan(_ settings: Settings.Page) -> PageGeometry {
                    GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: entry.side,
                                         settings: settings, resolution: raw.resolution, calibration: calibration)
                }
                started = Date()
                let before = Resampler.resample(raw, plan(plainSettings))
                let plainTime = Date().timeIntervalSince(started)
                started = Date()
                let geometry = plan(dewarpSettings)
                let after = Resampler.resample(raw, geometry)
                let dewarpTime = Date().timeIntervalSince(started)
                let bendBefore = residualBend(before, side: entry.side), bendAfter = residualBend(after, side: entry.side)
                func list(_ bends: [SheetOutline.Edge: Double]) -> String {
                    [SheetOutline.Edge.left, .right].map { e in bends[e].map { String(format: "%.2f", $0) } ?? "-" }.joined(separator: "/")
                }
                let result = try #require(geometry.dewarp)
                outcomes[result.outcome, default: 0] += 1
                report("\(name): bend left/right \(list(bendBefore)) -> \(list(bendAfter)) px; \(result.outcome.rawValue), "
                    + String(format: "rows shifted by up to %.2f px; detect %.3f -> %.3f s, plan and resample %.3f -> %.3f s",
                             result.shift, detectPlain, detectTraced, plainTime, dewarpTime))
                report("  \(result.detail)")
                worstBefore = max(worstBefore, bendBefore.values.max() ?? 0)
                worstAfter = max(worstAfter, bendAfter.values.max() ?? 0)
                for (edge, b) in bendBefore { worstIncrease = max(worstIncrease, (bendAfter[edge] ?? b) - b) }
            }
        }
        report(String(format: "largest bend %.2f px before, %.2f px after; largest increase on one edge %.2f px; ",
                      worstBefore, worstAfter, worstIncrease)
            + outcomes.map { "\($0.value) \($0.key.rawValue)" }.sorted().joined(separator: ", "))
        #expect(worstAfter <= worstBefore + 0.25)
        #expect(worstIncrease <= 0.5)
    }

    /// The check of the pivot model on documents: the angle of the text
    /// lines in strips along the feed (less the page's median) on the page
    /// deskewed only, against the turn the side edges predict, and how
    /// level the strips are with and without it.
    @Test func textStripsAgainstTheTurn() throws {
        let plainSettings = try uncropped(dewarp: false)
        var strips: [(predicted: Double, before: Double, after: Double)] = []
        for record in try sessions() {
            for entry in record.pages {
                let raw = try RasterPage.readPPM(entry.file, resolution: entry.resolution)
                guard let outline = SheetDetector.detect(raw, side: entry.side, traceSides: true) else { continue }
                let plain = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: entry.side,
                                                 settings: plainSettings, resolution: raw.resolution, calibration: calibration)
                let (rows, _) = Dewarp.plan(outline: outline, ends: nil, frameWidth: raw.width, frameHeight: raw.height,
                                            resolution: raw.resolution, feedScale: 1, side: entry.side, level: true)
                guard let rows, !rows.tilt.isEmpty else { continue }
                var turned = plain
                turned.rows = rows
                let before = Resampler.resample(raw, plain), after = Resampler.resample(raw, turned)
                let height = 450 * raw.resolution / 300, margin = 150 * raw.resolution / 300
                var found: [(Double, Double, Double)] = []
                for y0 in stride(from: margin, to: raw.height - height - margin, by: height / 2) {
                    let region = (x0: 0.12, y0: Double(y0) / Double(raw.height), x1: 0.88, y1: Double(y0 + height) / Double(raw.height))
                    let predicted = atan(Dewarp.RowMap.value(rows.tilt, Double(y0 + height / 2))) * 180 / .pi
                    guard let a = TextSkew.measure(before, region: region), a.sharpness >= TextSkew.clearPeak,
                          let b = TextSkew.measure(after, region: region), b.sharpness >= TextSkew.clearPeak else { continue }
                    found.append((predicted, a.angle, b.angle))
                }
                guard found.count >= 3 else { continue }
                let m = found.map(\.1).sorted()[found.count / 2], mAfter = found.map(\.2).sorted()[found.count / 2]
                // Strips far from the page's median hold text set at another
                // angle (a table, a stamp), not a turn of the sheet.
                strips += found.map { ($0.0, $0.1 - m, $0.2 - mAfter) }.filter { abs($0.1) <= 0.3 && abs($0.2) <= 0.3 }
            }
        }
        guard strips.count > 2 else { return }
        let n = Double(strips.count)
        let mp = strips.reduce(0) { $0 + $1.predicted } / n, mm = strips.reduce(0) { $0 + $1.before } / n
        var spp = 0.0, spm = 0.0, smm = 0.0
        for s in strips {
            spp += (s.predicted - mp) * (s.predicted - mp)
            spm += (s.predicted - mp) * (s.before - mm)
            smm += (s.before - mm) * (s.before - mm)
        }
        let slope = spm / spp, correlation = spm / (spp * smm).squareRoot()
        let error = (1 - correlation * correlation).squareRoot() / correlation * slope / (n - 2).squareRoot()
        func rms(_ values: [Double]) -> Double { (values.reduce(0) { $0 + $1 * $1 } / n).squareRoot() }
        if ProcessInfo.processInfo.environment["SCANSNAP_DEWARP_STRIPS"] != nil {
            report(strips.map { String(format: "%.4f %.4f %.4f", $0.predicted, $0.before, $0.after) }.joined(separator: "\n"))
        }
        report(String(format: "%d strips: the text turns by %.2f ± %.2f of the predicted turn (correlation %.2f); "
                      + "root mean square of the strips' angles %.4f° without the turn, %.4f° with it",
                      strips.count, slope, error, correlation, rms(strips.map(\.before)), rms(strips.map(\.after))))
    }

    /// The whole preparation of each sheet, with and without the dewarp:
    /// its details and its cost.
    @Test func throughThePipeline() throws {
        let resolved = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: [])
        var page = resolved.settings.page
        page.rotate = .degrees(0)
        page.rotateBack = .degrees(0)
        var times: [Bool: Double] = [:], sides = 0
        for record in try sessions() {
            for sheet in Set(record.pages.map(\.sheet)).sorted() {
                func raw(_ side: Side) throws -> RasterPage? {
                    try record.pages.first { $0.sheet == sheet && $0.side == side }.map { try RasterPage.readPPM($0.file, resolution: $0.resolution) }
                }
                let (front, back) = (try raw(.front), try raw(.back))
                for dewarp in [false, true] {
                    page.dewarp = dewarp
                    let processor = PageProcessor(page: page, calibration: calibration, orientation: nil, image: resolved.settings.image)
                    let started = Date()
                    let prepared = processor.prepareSheet(front: front, back: back)
                    times[dewarp, default: 0] += Date().timeIntervalSince(started)
                    guard dewarp else { continue }
                    for side in [prepared.front, prepared.back].compactMap({ $0 }) {
                        sides += 1
                        let lines = side.details.filter { $0.hasPrefix("dewarp:") }
                        #expect(lines.count == 1)
                        report("\(record.url.lastPathComponent) sheet \(sheet) \(side.side): \(lines.joined())")
                    }
                }
            }
        }
        guard sides > 0 else { return }
        report(String(format: "prepared %d sides in %.2f s without the dewarp, %.2f s with it: %.0f ms more per side",
                      sides, times[false] ?? 0, times[true] ?? 0, 1000 * ((times[true] ?? 0) - (times[false] ?? 0)) / Double(sides)))
    }
}
