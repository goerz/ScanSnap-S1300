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

/// The geometry steps for one side: sheet detection, deskew, crop, size
/// snapping, orientation, one resampling pass, and the blank test.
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

    /// Processes the side `raw` of a sheet; `front` is the front's size when
    /// this is the back of a sheet whose front was processed.
    /// `frontPage` is the processed front of the same sheet, for the
    /// show-through test on its back.
    public func process(_ raw: RasterPage, side: Side, front: SheetSize? = nil, frontPage: RasterPage? = nil) -> ProcessedSide {
        let outline = page.crop || page.deskew != .off ? SheetDetector.detect(raw, side: side) : nil
        // The front head's dark leading band and the back head's light
        // trailing band, corrected on the frame, where they lie along the
        // top or bottom edge whatever turn the page gets.
        let original = raw
        var raw = raw
        var band: EdgeBand.Result?
        var bandNotes: [String] = []
        // Streaks first: they are fixed columns of the sensor.
        var streaks: Streaks.Result?
        if image?.streaks == true, let outline {
            let repaired = Streaks.repair(raw, outline: outline, side: side)
            raw = repaired.page
            streaks = repaired.result
            if !repaired.result.columns.isEmpty {
                bandNotes.append("streaks repaired at columns \(repaired.result.columns.map(String.init).joined(separator: ", "))")
            }
        }
        let end: EdgeBand.End = side == .front ? .leading : .trailing
        if let outline, outline.edges[side == .front ? .top : .bottom] != nil {
            let corrected = EdgeBand.correct(raw, outline: outline, end: end)
            raw = corrected.page
            band = corrected.result
            if corrected.result.method == .none {
                bandNotes.append("no paper background at the \(end.rawValue) end, so its band is left alone")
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
        let unchanged = geometry.isIdentity(width: raw.width, height: raw.height)
        var output = unchanged ? raw : Resampler.resample(raw, geometry)
        var background: Background.Result?
        if let image {
            let processed = Background.process(output, setting: image.background, force: image.mode == .mono)
            output = processed.page
            background = processed.result
            bandNotes.append("background: \(processed.result.reason)")
        }
        let measure = BlankDetector.measure(output, other: frontPage,
                                            backing: outline.map { $0.backing / max(1, $0.paper) })
        let ink = measure.fraction
        var final = output
        var mode: ColorMode.Decision?
        var cleanup: Cleanup.Result?
        if let image {
            let decision = image.mode == .auto
                ? ColorMode.decide(output, background: background)
                : ColorMode.Decision(mode: image.mode, reason: "image.mode = \(image.mode.rawValue)", color: 0, gray: 0)
            mode = decision
            switch decision.mode {
            case .auto, .color: break
            case .gray: final = output.toGray()
            case .mono: final = output.binarized(image.binarize, threshold: image.threshold)
            }
            bandNotes.append("\(decision.mode.rawValue): \(decision.reason)")
            let cleaned = Cleanup.clean(final, despeckle: image.despeckle, edgeFill: image.edgeFill,
                                        paper: background?.decision == .keep ? background?.paper : nil)
            final = cleaned.page
            cleanup = cleaned.result
        }
        let multifeed = multifeedTolerance.flatMap { tolerance in
            geometry.measured.flatMap { Self.multifeed(width: $0.width, length: $0.length, snap: page.snap,
                                                       snapTolerance: page.snapTolerance, tolerance: tolerance) }
        }
        return ProcessedSide(page: final, tones: output, mode: mode, cleanup: cleanup, geometry: geometry, rotation: rotation,
                             inkFraction: ink, ink: measure,
                             blank: ink < page.blankThreshold, multifeed: multifeed, band: band, background: background,
                             notes: notes + geometry.notes, details: bandNotes,
                             streaks: streaks,
                             unchanged: unchanged && final.kind == original.kind && final.pixels == original.pixels)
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
