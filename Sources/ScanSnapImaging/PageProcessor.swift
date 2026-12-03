// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// Finds the upright orientation of a page from its text (processing.md §6).
public protocol OrientationDetector: Sendable {
    /// The clockwise quarter turn (0, 90, 180, or 270) that makes the text
    /// upright, or nil without a clear majority.
    func uprightRotation(_ page: RasterPage) -> Int?
}

/// One side, up to its continuous-tone page.
public struct PreparedSide: Sendable {
    public let side: Side
    /// The frame as read.
    let original: RasterPage
    public let tones: RasterPage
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
    /// The geometry leaves the frame as it is.
    let identity: Bool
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

    /// The steps up to the continuous-tone page: streaks, the edge band,
    /// geometry, orientation, resampling, and the background. `front` is
    /// the front's size when this is the back of a sheet whose front was
    /// prepared.
    public func prepare(_ raw: RasterPage, side: Side, front: SheetSize? = nil) -> PreparedSide {
        let outline = page.crop || page.deskew != .off ? SheetDetector.detect(raw, side: side) : nil
        let original = raw
        var raw = raw
        var details: [String] = []
        // Streaks first: they are fixed columns of the sensor.
        var streaks: Streaks.Result?
        if image?.streaks == true, let outline {
            let repaired = Streaks.repair(raw, outline: outline, side: side)
            raw = repaired.page
            streaks = repaired.result
            func columns(_ list: [Int]) -> String {
                (list.count == 1 ? "column " : "columns ") + list.map(String.init).joined(separator: ", ")
            }
            if !repaired.result.columns.isEmpty {
                details.append("streaks repaired at \(columns(repaired.result.columns))")
            }
            if !repaired.result.light.isEmpty {
                details.append("\(columns(repaired.result.light)) \(repaired.result.light.count == 1 ? "reads" : "read") light "
                    + "over the whole sheet, as when dust sat on the white strip during the calibration; clean the strip, or rescan")
            }
        }
        // The front head's dark leading band and the back head's light
        // trailing band, corrected on the frame, where they lie along the
        // top or bottom edge whatever turn the page gets.
        var band: EdgeBand.Result?
        let end: EdgeBand.End = side == .front ? .leading : .trailing
        if let outline, outline.edges[side == .front ? .top : .bottom] != nil {
            let corrected = EdgeBand.correct(raw, outline: outline, end: end)
            raw = corrected.page
            band = corrected.result
            if corrected.result.method == .none {
                details.append("no paper background at the \(end.rawValue) end, so its band is left alone")
            }
        }
        func plan(_ rotation: Int) -> PageGeometry {
            GeometryPlanner.plan(outline: outline, frameWidth: raw.width, frameHeight: raw.height, side: side,
                                 settings: page, resolution: raw.resolution, calibration: calibration,
                                 front: front, rotation: rotation)
        }
        var notes: [String] = []
        let setting = side == .front ? page.rotate : page.rotateBack
        var rotation = 0
        var geometry = plan(0)
        switch setting {
        case let .degrees(degrees):
            rotation = degrees
        case .auto:
            if let orientation {
                let scale = Self.previewHeight / Double(max(geometry.width, geometry.height))
                let preview = Resampler.resample(raw, geometry.scaled(by: min(1, scale)))
                if let found = orientation.uprightRotation(preview) {
                    rotation = found
                } else {
                    notes.append("orientation unclear, page left as scanned")
                }
            }
        }
        if rotation != 0 { geometry = plan(rotation) }
        let identity = geometry.isIdentity(width: raw.width, height: raw.height)
        var tones = identity ? raw : Resampler.resample(raw, geometry)
        var background: Background.Result?
        if let image {
            let processed = Background.process(tones, setting: image.background, force: image.mode == .mono)
            tones = processed.page
            background = processed.result
            details.append("background: \(processed.result.reason)")
        }
        let multifeed = multifeedTolerance.flatMap { tolerance in
            geometry.measured.flatMap { Self.multifeed(width: $0.width, length: $0.length, snap: page.snap,
                                                       snapTolerance: page.snapTolerance, tolerance: tolerance) }
        }
        return PreparedSide(side: side, original: original, tones: tones, geometry: geometry, rotation: rotation,
                            band: band, background: background, streaks: streaks,
                            backing: outline.map { $0.backing / max(1, $0.paper) }, multifeed: multifeed,
                            notes: notes + geometry.notes, details: details, identity: identity)
    }

    /// The rest: the blank test, the color mode, binarization, gamma, and
    /// cleanup. `other` is the other side's continuous-tone page, for
    /// telling show-through from marks of this side's own.
    public func finish(_ prepared: PreparedSide, other: RasterPage? = nil) -> ProcessedSide {
        let tones = prepared.tones
        var details = prepared.details
        let measure = BlankDetector.measure(tones, other: other, backing: prepared.backing)
        var final = tones
        var mode: ColorMode.Decision?
        var cleanup: Cleanup.Result?
        var lost: LostMarks?
        if let image {
            var decision = image.mode == .auto
                ? ColorMode.decide(tones, background: prepared.background)
                : ColorMode.Decision(mode: image.mode, reason: "image.mode = \(image.mode.rawValue)", color: 0, gray: 0)
            switch decision.mode {
            case .auto, .color: break
            case .gray: final = tones.toGray()
            case .mono:
                final = tones.binarized(image.binarize, threshold: image.threshold, brightness: image.brightness)
                // In automatic mode, black and white must not lose marks
                // of the page's own: faint ones make the page gray.
                if image.mode == .auto {
                    let marks = BlankDetector.lostMarks(tones: tones, mono: final, other: other, backing: prepared.backing)
                    lost = marks
                    if marks.fraction > ColorMode.lostLimit {
                        decision = ColorMode.Decision(mode: .gray, reason: String(format: "faint marks (%.3f%% of the page)",
                                                                                  marks.fraction * 100),
                                                      color: decision.color, gray: decision.gray)
                        final = tones.toGray()
                    }
                }
            }
            mode = decision
            details.append("\(decision.mode.rawValue): \(decision.reason)")
            final = final.applyingGamma(image.gamma)
            let background = prepared.background
            let cleaned = Cleanup.clean(final, despeckle: image.despeckle, edgeFill: image.edgeFill,
                                        paper: background?.decision == .keep ? background?.paper : nil)
            final = cleaned.page
            cleanup = cleaned.result
        }
        let original = prepared.original
        return ProcessedSide(page: final, tones: tones, mode: mode, cleanup: cleanup, lost: lost,
                             geometry: prepared.geometry, rotation: prepared.rotation,
                             inkFraction: measure.fraction, ink: measure,
                             blank: measure.fraction < page.blankThreshold, multifeed: prepared.multifeed,
                             band: prepared.band, background: prepared.background,
                             notes: prepared.notes, details: details, streaks: prepared.streaks,
                             unchanged: prepared.identity && final.kind == original.kind && final.pixels == original.pixels)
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
        PageGeometry(width: max(1, Int((Double(width) * factor).rounded())), height: max(1, Int((Double(height) * factor).rounded())),
                     origin: origin, dx: dx / factor, dy: dy / factor,
                     sheet: sheet.map { ($0.x0 * factor, $0.y0 * factor, $0.x1 * factor, $0.y1 * factor) },
                     angle: angle, angleSource: angleSource, feedScale: feedScale, snapped: snapped,
                     sheetSize: sheetSize, notes: notes)
    }

    /// Whether the output is the frame itself, pixel for pixel.
    func isIdentity(width frameWidth: Int, height frameHeight: Int) -> Bool {
        width == frameWidth && height == frameHeight && sheet == nil
            && origin == SIMD2(0, 0) && dx == SIMD2(1, 0) && dy == SIMD2(0, 1)
    }
}
