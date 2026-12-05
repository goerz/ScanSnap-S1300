// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// Finds the upright orientation of a page from its text (Docs/processing.md,
/// "Turning upright").
public protocol OrientationDetector: Sendable {
    /// The clockwise quarter turn (0, 90, 180, or 270) that makes the text
    /// upright, or nil without a clear majority.
    func uprightRotation(_ page: RasterPage) -> Int?
}

/// One side, up to its continuous-tone page.
public struct PreparedSide: Sendable {
    public let side: Side
    /// The frame as read, where the page may come out as it: the geometry
    /// leaves it as it is, and neither the streaks nor the edge band
    /// changed it. Nil otherwise, so that the frame is not held for nothing.
    let original: RasterPage?
    public let tones: RasterPage
    /// The page before the background was flattened, when it was: the
    /// crease test looks for a bright band that the flattening clips.
    var unflattened: RasterPage? = nil
    public let geometry: PageGeometry
    public let rotation: Int
    let band: EdgeBand.Result?
    let background: Background.Result?
    let streaks: Streaks.Result?
    /// The backing's level relative to the paper, for finding holes.
    let backing: Double?
    let multifeed: String?
    let notes: [String]
    let details: [String]
}

/// One side, processed.
public struct ProcessedSide: Sendable {
    /// The page in its final kind (color, gray, or black and white).
    public let page: RasterPage
    /// The page before the color mode reduced it, for the show-through
    /// test on the back of the same sheet.
    public let tones: RasterPage
    /// The color mode decision, or nil without tone settings.
    public let mode: ColorMode.Decision?
    /// What despeckle and edge cleanup removed, or nil without tone
    /// settings.
    public let cleanup: Cleanup.Result?
    /// What black and white would lose, when automatic mode considered it.
    public let lost: LostMarks?
    public let geometry: PageGeometry
    /// Clockwise degrees applied.
    public let rotation: Int
    public let inkFraction: Double
    /// The ink measure behind `inkFraction` and `blank`.
    public let ink: InkMeasure
    /// The verdict: less ink than `page.blank_threshold`. Whether the page
    /// is left out is decided for the whole session at the save.
    public let blank: Bool
    /// Why the sheet may be two sheets fed together, or nil.
    public let multifeed: String?
    /// The band correction at the front's leading or the back's trailing
    /// end, or nil without a detected edge there.
    public let band: EdgeBand.Result?
    /// The background decision, or nil without tone settings.
    public let background: Background.Result?
    public let notes: [String]
    /// Things worth saying with -v only.
    public let details: [String]
    /// The streak repair, or nil when it did not run.
    public let streaks: Streaks.Result?
    /// The page is the raw frame as it was (nothing to crop, turn, or
    /// straighten).
    public let unchanged: Bool
    /// For a blank page: the share of faint marks of its own that black
    /// and white would lose (`LostMarks`, creases and the other side's
    /// marks cleared).
    public var faintMarks: Double? = nil
    /// What `image.text_contrast` did, or nil when it did not run.
    public var textContrast: TextContrast.Result? = nil
    /// What `image.bleed_through` did, or nil when it did not run.
    public var bleedThrough: BleedThrough.Result? = nil
    /// What `image.dust` did, or nil when it did not run.
    public var dust: Dust.Result? = nil
}

/// The steps for one side: streaks, the edge band, sheet detection,
/// deskew, crop, size snapping, orientation, one resampling pass, the
/// background, the blank test, the color mode, and cleanup.
public struct PageProcessor: Sendable {
    public let page: Settings.Page
    public let calibration: GeometryCalibration
    public let orientation: (any OrientationDetector)?
    /// `scan.multifeed_tolerance` when `scan.multifeed` is "length".
    public let multifeedTolerance: Length?
    /// The tone settings; without them the page keeps its tones.
    public let image: Settings.Image?

    /// The preview for the orientation is this tall.
    static let previewHeight = 1400.0

    public init(page: Settings.Page, calibration: GeometryCalibration, orientation: (any OrientationDetector)?,
                multifeedTolerance: Length? = nil, image: Settings.Image? = nil) {
        self.image = image
        self.page = page
        self.calibration = calibration
        self.orientation = orientation
        self.multifeedTolerance = multifeedTolerance
    }

    /// Processes one side on its own: `prepare`, then `finish` with
    /// `other`, the other side's continuous-tone page when it is known.
    public func process(_ raw: RasterPage, side: Side, front: SheetSize? = nil, frontPage: RasterPage? = nil) -> ProcessedSide {
        finish(prepare(raw, side: side, front: front), other: frontPage)
    }

    /// One side up to its orientation: the frame with streaks and the edge
    /// band corrected, its outline, and the turn that makes it upright (nil
    /// when automatic orientation found no clear answer).
    public struct Analysis: Sendable {
        let side: Side
        /// The frame with streaks and the edge band corrected.
        let raw: RasterPage
        /// Neither the streaks nor the edge band changed the frame.
        let untouched: Bool
        let outline: SheetOutline?
        let band: EdgeBand.Result?
        let streaks: Streaks.Result?
        var details: [String]
        /// The clockwise turn, or nil when it is to be decided.
        public let rotation: Int?
        /// The turn came from `page.rotate` or `page.rotate_back`.
        let fixed: Bool
        /// The text lines' angle, where the deskew needs it.
        var textAngle: Double? = nil
        /// A side without ink: its text peak was dropped, and the edges
        /// straighten it.
        var withoutInk = false
        /// For the dewarp, the top and bottom edges of a sheet as wide as
        /// the frame, which has no outline.
        var ends: SheetOutline? = nil
    }

    /// The outline of one side, when cropping, deskewing, or the dewarp
    /// needs it.
    public func outline(_ raw: RasterPage, side: Side) -> SheetOutline? {
        page.crop || page.deskew != .off || page.dewarp ? SheetDetector.detect(raw, side: side, traceSides: page.deskew != .off || page.dewarp) : nil
    }

    /// Streaks, the edge band, and the orientation of one side. `outline`
    /// is the side's outline, already completed from the other side's.
    public func analyze(_ raw: RasterPage, side: Side, outline: SheetOutline?) -> Analysis {
        let original = raw
        var raw = raw
        var details: [String] = []
        if let outline, !outline.borrowed.isEmpty {
            let names = SheetOutline.Edge.allCases.filter { outline.borrowed.contains($0) }.map(\.rawValue)
            details.append("\(names.joined(separator: ", ")) edge\(names.count == 1 ? "" : "s") taken from the "
                + (side == .front ? "back" : "front"))
        }
        // Streaks first: they are fixed columns of the sensor.
        var streaks: Streaks.Result?
        if image?.streaks == true, let outline {
            let repaired = Streaks.repair(raw, outline: outline, side: side)
            raw = repaired.page
            streaks = repaired.result
            if let summary = repaired.result.summary { details.append(summary) }
            // Light columns that show as a line are warned about by the
            // caller, once per run and head: the calibration, and with it
            // the columns, stays for the batch.
            if let note = repaired.result.lightNote, !repaired.result.lightIsVisible { details.append(note) }
        }
        // The front head's dark leading band and the back head's light
        // trailing band, corrected on the frame, where they lie along the
        // top or bottom edge whatever turn the page gets.
        var band: EdgeBand.Result?
        let end: EdgeBand.End = side == .front ? .leading : .trailing
        let bandEdge: SheetOutline.Edge = side == .front ? .top : .bottom
        if let outline, outline.edges[bandEdge] != nil, !outline.borrowed.contains(bandEdge) {
            let corrected = EdgeBand.correct(raw, outline: outline, end: end)
            raw = corrected.page
            band = corrected.result
            if corrected.result.method == .none {
                details.append("no paper background at the \(end.rawValue) end, so its band is left alone")
            }
        }
        let setting = side == .front ? page.rotate : page.rotateBack
        var rotation: Int?
        var fixed = false
        switch setting {
        case let .degrees(degrees):
            rotation = degrees
            fixed = true
        case .auto:
            if let orientation {
                let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: side,
                                                    settings: page, resolution: raw.resolution, calibration: calibration)
                let scale = Self.previewHeight / Double(max(geometry.width, geometry.height))
                rotation = orientation.uprightRotation(Resampler.resample(raw, geometry.scaled(by: min(1, scale))))
            } else {
                rotation = 0
            }
        }
        // The text lines, for `deskew = "text"`, and for "auto" where the
        // sheet shows no edge. Measured on the frame turned upright, since
        // a projection profile needs the lines across.
        var textAngle: Double?
        let edges = outline.map { o in SheetOutline.Edge.allCases.contains { o.angle($0) != nil } } ?? false
        if page.deskew == .text || (page.deskew == .auto && !edges) {
            let turned = rotation.map { raw.quarterTurned($0) } ?? raw
            if let found = TextSkew.measure(turned), found.sharpness >= TextSkew.clearPeak, abs(found.angle) < 1.49 {
                textAngle = found.angle
                details.append(String(format: "text lines at %+.2f° (peak %.1f times the median)", found.angle, found.sharpness))
            } else {
                details.append("no clear text lines")
            }
        }
        var analysis = Analysis(side: side, raw: raw, untouched: raw.pixels == original.pixels, outline: outline, band: band,
                                streaks: streaks, details: details, rotation: rotation, fixed: fixed, textAngle: textAngle)
        // A sheet as wide as the frame has no outline; the dewarp can still
        // go by its top and bottom edges.
        if page.dewarp, outline.map({ o in o.edges.keys.allSatisfy { o.borrowed.contains($0) } }) ?? true {
            analysis.ends = SheetDetector.ends(original, side: side)
        }
        return analysis
    }

    /// Both sides of a sheet up to their continuous-tone pages. The sides
    /// share one outline (each takes the edges it lacks from the other),
    /// the back takes the front's size, and a side without readable text
    /// takes the other side's turn, so that both share the top edge.
    public func prepareSheet(front: RasterPage?, back: RasterPage?) -> (front: PreparedSide?, back: PreparedSide?) {
        let own = (front: front.flatMap { outline($0, side: .front) }, back: back.flatMap { outline($0, side: .back) })
        let a = front.map { raw in
            analyze(raw, side: .front, outline: SheetOutline.completed(own.front, other: own.back, side: .front, resolution: raw.resolution))
        }
        let b = back.map { raw in
            analyze(raw, side: .back, outline: SheetOutline.completed(own.back, other: own.front, side: .back, resolution: raw.resolution))
        }
        // The back sees the sheet turned over about the feed: a quarter
        // turn one way on the front is a quarter turn the other way on the
        // back.
        func taken(from other: Analysis?) -> Int? {
            other?.rotation.map { (360 - $0) % 360 }
        }
        func both(_ a: Analysis?, _ b: Analysis?) -> (PreparedSide?, PreparedSide?) {
            let preparedFront = a.map { prepare($0, front: nil, rotation: $0.rotation ?? taken(from: b), from: b == nil ? nil : "back") }
            let preparedBack = b.map { prepare($0, front: preparedFront?.geometry.sheetSize, rotation: $0.rotation ?? taken(from: a),
                                               from: a == nil ? nil : "front") }
            return (preparedFront, preparedBack)
        }
        let first = both(a, b)
        // Under "text", a side without ink has no text lines to go by: the
        // peak it shows comes from the paper and its edges. It takes the
        // sheet's edges instead.
        func withoutInk(_ analysis: Analysis?, _ side: PreparedSide?, other: PreparedSide?) -> Analysis? {
            guard page.deskew == .text, var analysis, analysis.textAngle != nil, let side,
                  let outline = analysis.outline, SheetOutline.Edge.allCases.contains(where: { outline.angle($0) != nil }),
                  BlankDetector.measure(side.tones, other: other?.tones, backing: side.backing).fraction < page.blankThreshold
            else { return nil }
            analysis.textAngle = nil
            analysis.withoutInk = true
            analysis.details.append("no ink on this side, so its edges straighten it, not the text lines")
            return analysis
        }
        let newA = withoutInk(a, first.0, other: first.1), newB = withoutInk(b, first.1, other: first.0)
        guard newA != nil || newB != nil else { return first }
        return both(newA ?? a, newB ?? b)
    }

    /// The steps up to the continuous-tone page for one side on its own:
    /// streaks, the edge band, geometry, orientation, resampling, and the
    /// background. `front` is the front's size when this is the back of a
    /// sheet whose front was prepared.
    public func prepare(_ raw: RasterPage, side: Side, front: SheetSize? = nil) -> PreparedSide {
        let analysis = analyze(raw, side: side, outline: outline(raw, side: side))
        return prepare(analysis, front: front, rotation: analysis.rotation, from: nil)
    }

    /// Geometry, resampling, and the background, with the turn decided:
    /// `rotation` nil leaves the page as scanned. `from` names the side a
    /// turn that the analysis did not find was taken from.
    func prepare(_ analysis: Analysis, front: SheetSize?, rotation: Int?, from: String?) -> PreparedSide {
        let side = analysis.side, raw = analysis.raw, outline = analysis.outline
        var notes: [String] = []
        var details = analysis.details
        if analysis.rotation == nil {
            if let rotation, let from {
                details.append("orientation unclear, so the page takes the \(from)'s (\(rotation)°)")
            } else {
                notes.append("orientation unclear, page left as scanned")
            }
        }
        let geometry = GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: side,
                                            settings: page, resolution: raw.resolution, calibration: calibration,
                                            front: front, rotation: rotation ?? 0, textAngle: analysis.textAngle,
                                            ends: analysis.ends)
        if let dewarp = geometry.dewarp { details.append(dewarp.detail) }
        let identity = geometry.isIdentity(width: raw.width, height: raw.height)
        var tones = identity ? raw : Resampler.resample(raw, geometry)
        var background: Background.Result?
        var unflattened: RasterPage?
        if let image {
            let processed = Background.process(tones, setting: image.background, force: image.mode == .mono)
            if processed.result.decision == .white { unflattened = tones }
            tones = processed.page
            background = processed.result
            details.append("background: \(processed.result.reason)"
                + (processed.result.whitePoint.map { String(format: ", white at %.3f/%.3f/%.3f of the paper", $0.0, $0.1, $0.2) } ?? ""))
        }
        let multifeed = multifeedTolerance.flatMap { tolerance in
            geometry.measured.flatMap { Self.multifeed(width: $0.width, length: $0.length, snap: page.snap,
                                                       snapTolerance: page.snapTolerance, tolerance: tolerance) }
        }
        return PreparedSide(side: side, original: identity && analysis.untouched ? raw : nil, tones: tones,
                            unflattened: unflattened, geometry: geometry, rotation: rotation ?? 0,
                            band: analysis.band, background: background, streaks: analysis.streaks,
                            backing: outline.map { $0.backing / max(1, $0.paper) }, multifeed: multifeed,
                            notes: notes + geometry.notes.filter { !(analysis.withoutInk && $0.hasPrefix("no clear text lines")) },
                            details: details)
    }

    /// The rest: the blank test, the color mode, binarization, gamma, and
    /// cleanup. `other` is the other side's continuous-tone page, for
    /// telling show-through from marks of this side's own.
    public func finish(_ prepared: PreparedSide, other: RasterPage? = nil) -> ProcessedSide {
        var tones = prepared.tones
        // The output's tones: with the white point, where there is one.
        var output = prepared.background?.whitePoint.map { Background.whitened(tones, white: $0) } ?? tones
        var details = prepared.details
        // The blank test tells show-through apart by itself, on the page as it is.
        let measure = BlankDetector.measure(tones, other: other, backing: prepared.backing)
        var bleedThrough: BleedThrough.Result?
        if let image, image.bleedThrough {
            if Self.paperLevel(prepared.background) == nil
                || (prepared.background?.coverage ?? 0) < BleedThrough.minimumCoverage {
                details.append(String(format: "bleed-through: paper covers %.0f%% of the page, too little",
                                      (prepared.background?.coverage ?? 0) * 100))
            } else if let other {
                let cleaned = BleedThrough.suppress(tones: tones, output: output, other: other)
                (tones, output, bleedThrough) = (cleaned.tones, cleaned.output, cleaned.result)
                details.append(String(format: "bleed-through: %d marks of the other side painted over (%.3f%% of the page)",
                                      cleaned.result.marks, cleaned.result.fraction * 100))
            } else {
                details.append("bleed-through: no other side")
            }
        }
        var final = output
        var mode: ColorMode.Decision?
        var cleanup: Cleanup.Result?
        var lost: LostMarks?
        var textContrast: TextContrast.Result?
        var dust: Dust.Result?
        if let image {
            var decision = image.mode == .auto
                ? ColorMode.decide(tones, background: prepared.background)
                : ColorMode.Decision(mode: image.mode, reason: "image.mode = \(image.mode.rawValue)", color: 0, gray: 0)
            switch decision.mode {
            case .auto, .color: break
            case .gray: final = output.toGray()
            case .mono:
                final = tones.binarized(image.binarize, threshold: image.threshold, brightness: image.brightness)
                // In automatic mode, black and white must not lose marks
                // of the page's own: faint ones make the page gray.
                if image.mode == .auto {
                    let marks = BlankDetector.lostMarks(tones: tones, mono: final, other: other, backing: prepared.backing,
                                                        unflattened: prepared.unflattened)
                    lost = marks
                    if marks.fraction > ColorMode.lostLimit {
                        decision = ColorMode.Decision(mode: .gray, reason: String(format: "faint marks (%.3f%% of the page)",
                                                                                  marks.fraction * 100),
                                                      color: decision.color, gray: decision.gray)
                        final = output.toGray()
                    }
                }
            }
            mode = decision
            details.append("\(decision.mode.rawValue): \(decision.reason)")
            if image.textContrast, final.kind != .mono {
                if let paper = Self.paperLevel(prepared.background) {
                    let (page, result) = TextContrast.apply(final, paper: paper)
                    final = page
                    textContrast = result
                    details.append(String(format: "text contrast: %.2f%% of the page darkened", result.darkened * 100))
                } else {
                    details.append("text contrast: no paper to set the text against")
                }
            }
            final = final.applyingGamma(image.gamma)
            if image.dust, final.kind != .mono {
                let cleaned = Dust.clean(final)
                final = cleaned.page
                dust = cleaned.result
                details.append("dust: \(cleaned.result.specks) speck\(cleaned.result.specks == 1 ? "" : "s") painted over")
            }
            let geometry = prepared.geometry
            let cleaned = Cleanup.clean(final, despeckle: image.despeckle, edgeFill: image.edgeFill,
                                        onSheet: geometry.boundary == nil ? nil : { geometry.onSheet(x: $0, y: $1) })
            final = cleaned.page
            cleanup = cleaned.result
            if image.depth < 8 && final.kind == .gray {
                final = final.quantized(bits: image.depth)
                details.append("gray with \(image.depth) bits (\(1 << image.depth) levels)")
            }
        }
        let blank = measure.fraction < page.blankThreshold
        var faintMarks: Double?
        if blank, measure.faint > InkMeasure.faintFloor, let image {
            let mono = lost != nil ? final : tones.binarized(image.binarize, threshold: image.threshold, brightness: image.brightness)
            faintMarks = (lost ?? BlankDetector.lostMarks(tones: tones, mono: mono, other: other, backing: prepared.backing,
                                                          unflattened: prepared.unflattened)).fraction
        }
        // A fixed size, last: the analysis above saw the page as "auto"
        // makes it.
        var canvas = false
        if case let .fixed(size) = page.size {
            let target = PageCanvas.size(size, width: final.width, height: final.height, resolution: final.resolution,
                                         tolerance: page.snapTolerance)
            if target.width != final.width || target.height != final.height {
                let verb = final.width <= target.width && final.height <= target.height ? "placed in the middle of"
                    : final.width >= target.width && final.height >= target.height ? "cut to" : "placed in the middle of and cut to"
                details.append("\(verb) \(size)\(target.turned ? " turned" : "") (\(target.width) x \(target.height))")
                final = PageCanvas.place(final, width: target.width, height: target.height)
                tones = PageCanvas.place(tones, width: target.width, height: target.height)
                canvas = true
            }
        }
        var side = ProcessedSide(page: final, tones: tones, mode: mode, cleanup: cleanup, lost: lost,
                             geometry: prepared.geometry, rotation: prepared.rotation,
                             inkFraction: measure.fraction, ink: measure,
                             blank: blank, multifeed: prepared.multifeed,
                             band: prepared.band, background: prepared.background,
                             notes: prepared.notes, details: details, streaks: prepared.streaks,
                             unchanged: !canvas && prepared.original.map { final.kind == $0.kind && final.pixels == $0.pixels } ?? false)
        side.faintMarks = faintMarks
        side.textContrast = textContrast
        side.bleedThrough = bleedThrough
        side.dust = dust
        return side
    }

    /// The paper's luminance on the output page: white where the background
    /// was flattened, the measured paper where it was kept, nil where the
    /// page has no paper background (a photograph).
    static func paperLevel(_ background: Background.Result?) -> Double? {
        guard let background else { return nil }
        if background.decision == .white { return 255 }
        guard background.coverage >= Background.paperCoverage, let (r, g, b) = background.paper else { return nil }
        return 0.299 * r + 0.587 * g + 0.114 * b
    }

    /// The multifeed rule of `scan.multifeed = "length"`: a sheet whose
    /// width is that of a `page.snap` size (either way round), and which is
    /// longer than every such size by more than `tolerance`, may be two
    /// sheets overlapping. Sheets of other widths are never flagged, so that
    /// a mixed stack does not warn on every odd size. Returns the reason,
    /// or nil.
    public static func multifeed(width: Double, length: Double, snap: [PaperSize], snapTolerance: Length,
                                 tolerance: Length) -> String? {
        let lengths = snap.flatMap { size in
            [(size.width.millimeters, size.height.millimeters, size.description),
             (size.height.millimeters, size.width.millimeters, size.description + " sideways")]
        }.filter { abs($0.0 - width) <= snapTolerance.millimeters }
        guard let longest = lengths.max(by: { $0.1 < $1.1 }), length > longest.1 + tolerance.millimeters else { return nil }
        return String(format: "%.0f mm long, %.0f mm more than %@ at its width", length, length - longest.1, longest.2)
    }
}

extension PageGeometry {
    /// The same page at `factor` times the size.
    func scaled(by factor: Double) -> PageGeometry {
        var scaled = PageGeometry(width: max(1, Int((Double(width) * factor).rounded())),
                                  height: max(1, Int((Double(height) * factor).rounded())),
                                  origin: origin, dx: dx / factor, dy: dy / factor,
                                  sheet: sheet.map { ($0.x0 * factor, $0.y0 * factor, $0.x1 * factor, $0.y1 * factor) },
                                  angle: angle, angleSource: angleSource, feedScale: feedScale, snapped: snapped,
                                  sheetSize: sheetSize, notes: notes)
        // The correction is in frame rows, the same at any output size.
        scaled.rows = rows
        return scaled
    }

    /// Whether the output is the frame itself, pixel for pixel.
    func isIdentity(width frameWidth: Int, height frameHeight: Int) -> Bool {
        width == frameWidth && height == frameHeight && sheet == nil && rows == nil
            && origin == SIMD2(0, 0) && dx == SIMD2(1, 0) && dy == SIMD2(0, 1)
    }
}
