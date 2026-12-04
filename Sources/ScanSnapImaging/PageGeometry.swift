// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// The geometry of one side (Docs/processing.md, "Finding the sheet" and
// "Straightening, cropping, and the size"). The scan is an affine image of
// the sheet: p = K · S · R(θ) · q, where q is a point on the sheet, R(θ) the
// sheet's rotation, S the scanner's shear (the feed is not quite
// perpendicular to the sensor line), and K the feed scale, which stretches
// the feed axis only. The output page is the inverse of that map, composed
// with the crop, the snapped size, and the orientation into one affine
// transform, so that the image is resampled once. The dewarp, when on, adds a
// correction per frame row to that transform (Dewarp.swift), in the same
// pass.

import Foundation
import ScanSnapCore

/// Per-unit constants of the scanner's geometry, measured, never built in.
public struct GeometryCalibration: Equatable, Sendable {
    /// The text angle minus the side-edge angle, per head, in degrees: the
    /// shear of the scan. The sign differs between the heads because the
    /// back head sees the sheet mirrored.
    public var shearFront: Double
    public var shearBack: Double
    /// Scanned length over true length along the feed, for sheets that do
    /// not snap to a standard size.
    public var feedScale: Double?
    /// Scanned width over true width across the feed: the sensor's pixel
    /// pitch against its nominal 300 dpi. It applies to every sheet, in the
    /// same affine map; snapping never changes the width.
    public var crossScale: Double
    /// Where the feed turns the sheet, for the dewarp: a property of the
    /// mechanism, so the S1300's values are built in.
    public var pivot: FeedPivot

    public init(shearFront: Double = 0, shearBack: Double = 0, feedScale: Double? = nil, crossScale: Double = 1,
                pivot: FeedPivot = .s1300) {
        self.shearFront = shearFront
        self.shearBack = shearBack
        self.feedScale = feedScale
        self.crossScale = crossScale
        self.pivot = pivot
    }

    public static let none = GeometryCalibration()

    public func shear(_ side: Side) -> Double { side == .front ? shearFront : shearBack }

    /// The file holding this unit's values, in the config folder.
    public static func url(configDirectory: URL) -> URL {
        configDirectory.appending(path: "calibration/geometry.toml")
    }

    public struct LoadError: Error, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
    }

    /// Reads `geometry.toml`: `shear_front_deg`, `shear_back_deg`,
    /// `feed_scale`, `cross_scale`, `pivot_distance_mm`,
    /// `head_distance_mm`, `pivot_offset_mm` (all optional), and `note`, a
    /// free-text account of how and when the values were measured. A
    /// missing file gives zeros, and the built-in pivot.
    public static func load(_ url: URL) throws(LoadError) -> GeometryCalibration {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        let values: [String: TOMLValue]
        do {
            values = try TOMLReader.parse(String(contentsOf: url, encoding: .utf8))
        } catch {
            throw LoadError(message: "\(url.path): \(error)")
        }
        func number(_ key: String, in range: ClosedRange<Double>) throws(LoadError) -> Double? {
            switch values[key] {
            case nil: return nil
            case let .float(v)? where range.contains(v): return v
            case let .integer(v)? where range.contains(Double(v)): return Double(v)
            default: throw LoadError(message: "\(url.path): \(key) must be a number from \(range.lowerBound) to \(range.upperBound)")
            }
        }
        let known: Set = ["shear_front_deg", "shear_back_deg", "feed_scale", "cross_scale",
                          "pivot_distance_mm", "head_distance_mm", "pivot_offset_mm", "note"]
        if let unknown = values.keys.sorted().first(where: { !known.contains($0) }) {
            throw LoadError(message: "\(url.path): unknown key \(unknown)")
        }
        return GeometryCalibration(shearFront: try number("shear_front_deg", in: -2...2) ?? 0,
                                   shearBack: try number("shear_back_deg", in: -2...2) ?? 0,
                                   feedScale: try number("feed_scale", in: 0.9...1.1),
                                   crossScale: try number("cross_scale", in: 0.9...1.1) ?? 1,
                                   pivot: FeedPivot(distanceMM: try number("pivot_distance_mm", in: 0...100) ?? FeedPivot.s1300.distanceMM,
                                                    headDistanceMM: try number("head_distance_mm", in: 0...50)
                                                        ?? FeedPivot.s1300.headDistanceMM,
                                                    offsetMM: try number("pivot_offset_mm", in: -100...100) ?? FeedPivot.s1300.offsetMM))
    }
}

/// The size of the front of a sheet, which the back takes over.
public struct SheetSize: Equatable, Sendable {
    /// Output pixels.
    public let width: Int
    public let height: Int
    /// The feed scale that the front's snapping found or assumed.
    public let feedScale: Double
}

/// A 2 × 2 matrix acting on column vectors.
struct Matrix2: Equatable {
    var a, b, c, d: Double // [[a, b], [c, d]]

    static let identity = Matrix2(a: 1, b: 0, c: 0, d: 1)
    static func rotation(degrees: Double) -> Matrix2 {
        let r = degrees * .pi / 180
        return Matrix2(a: cos(r), b: -sin(r), c: sin(r), d: cos(r))
    }

    static func * (m: Matrix2, n: Matrix2) -> Matrix2 {
        Matrix2(a: m.a * n.a + m.b * n.c, b: m.a * n.b + m.b * n.d,
                c: m.c * n.a + m.d * n.c, d: m.c * n.b + m.d * n.d)
    }

    static func * (m: Matrix2, v: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(m.a * v.x + m.b * v.y, m.c * v.x + m.d * v.y)
    }

    var inverse: Matrix2 {
        let det = a * d - b * c
        return Matrix2(a: d / det, b: -b / det, c: -c / det, d: a / det)
    }
}

/// Where each output pixel comes from: `source = origin + x * dx + y * dy`
/// for the output position `(x, y)` (pixel centers at `i + 0.5`). Output
/// positions outside `sheet` are not on the sheet and come out white.
public struct PageGeometry: Sendable {
    public let width: Int
    public let height: Int
    public let origin: SIMD2<Double>
    public let dx: SIMD2<Double>
    public let dy: SIMD2<Double>
    /// The part of the output that shows the sheet, in output pixels, or nil
    /// for all of it.
    public let sheet: (x0: Double, y0: Double, x1: Double, y1: Double)?

    // What was measured and decided, for the report and session.toml.
    /// The sheet's angle θ in degrees, and where it came from.
    public let angle: Double
    public let angleSource: String
    public let feedScale: Double
    /// The snapped size's name, if the sheet snapped.
    public let snapped: String?
    /// The size of the sheet as output, for the back of the same sheet.
    public let sheetSize: SheetSize?
    /// The sheet's measured width and length along the feed in millimeters
    /// (the length corrected by the calibrated feed scale, if any), when
    /// this side measured them; nil for a back that took its front's size,
    /// or without a crop.
    public var measured: (width: Double, length: Double)? = nil
    /// Things worth saying on stderr (fallbacks).
    public let notes: [String]
    /// Where the sheet ends in the frame, when it was cropped.
    public var boundary: SheetBoundary? = nil
    /// The dewarp's correction per frame row, applied after the affine map,
    /// or nil for the affine map alone.
    public var rows: Dewarp.RowMap? = nil
    /// What the dewarp found, when it was asked for.
    public var dewarp: Dewarp.Result? = nil
    /// Why the sheet turned while it was fed (`Dewarp.turnedInFeed`), or nil.
    public var turnedInFeed: String? = nil

    public func source(x: Double, y: Double) -> SIMD2<Double> {
        let p = origin + x * dx + y * dy
        return rows?.apply(p) ?? p
    }

    /// Whether the output pixel `(x, y)` shows the sheet (true without a
    /// crop).
    public func onSheet(x: Int, y: Int) -> Bool {
        guard let boundary else { return true }
        let p = source(x: Double(x) + 0.5, y: Double(y) + 0.5)
        return boundary.contains(x: p.x, y: p.y)
    }
}

public enum GeometryPlanner {
    /// Angles above this are taken as a failed estimate.
    static let maxAngle = 5.0

    /// Plans the output of one side.
    /// - Parameters:
    ///   - outline: the detected sheet, or nil when no backing was visible.
    ///   - front: for a back side, the size of the front of the same sheet.
    ///   - rotation: clockwise quarter turns in degrees (0, 90, 180, 270).
    ///   - textAngle: the angle of the text lines, when measured: used with
    ///     `deskew = "text"`, and with "auto" where no sheet edge is found.
    ///     Text lines are not sheared, so it is θ itself, like the top and
    ///     bottom edges.
    ///   - ends: for the dewarp, the top and bottom edges of a sheet as wide
    ///     as the frame, which has no outline (`SheetDetector.ends`).
    public static func plan(outline: SheetOutline?, frameWidth: Int, frameHeight: Int, side: Side,
                            settings: Settings.Page, resolution: Int, calibration: GeometryCalibration,
                            front: SheetSize? = nil, rotation: Int = 0, textAngle: Double? = nil,
                            ends: SheetOutline? = nil) -> PageGeometry {
        // The dewarp's side edges, traced first: when it uses them, the
        // deskew takes its angle from the same edges, so that an edge it
        // set aside (one traced over part of the sheet) does not turn the
        // page either.
        let traced = settings.dewarp ? Dewarp.traceSides(outline, frameHeight: frameHeight, scale: Double(resolution) / 300) : nil
        var geometry = affine(outline: outline, frameWidth: frameWidth, frameHeight: frameHeight, side: side,
                              settings: settings, resolution: resolution, calibration: calibration, front: front,
                              rotation: rotation, textAngle: textAngle, sideTrace: traced?.trace)
        let turned = settings.deskew != .off ? Dewarp.turnedInFeed(outline, frameHeight: frameHeight, resolution: resolution) : nil
        geometry.turnedInFeed = turned
        guard settings.dewarp else { return geometry }
        if geometry.angleSource == "none" && geometry.notes.contains(where: { $0.contains("too large to trust") }) {
            geometry.dewarp = Dewarp.Result(outcome: .refused, source: "", shift: 0, turn: 0,
                                            detail: "dewarp: the sheet's angle is not trusted, so the page is not dewarped either")
            return geometry
        }
        // The feed scale only enters to second order; without a crop the
        // map has none, and the calibrated one is the best guess.
        let feedScale = geometry.sheetSize == nil ? calibration.feedScale ?? 1 : geometry.feedScale
        // The turn is taken relative to the deskew's angle when that came
        // from the same edges; otherwise only its change along the sheet.
        let level = geometry.angleSource != "side edges" && geometry.angleSource != "one side edge"
        let (rows, result) = Dewarp.plan(outline: outline, ends: ends, frameWidth: frameWidth, frameHeight: frameHeight,
                                         resolution: resolution, feedScale: feedScale, side: side, pivot: calibration.pivot,
                                         level: level, traced: traced)
        // A page the dewarp leaves alone comes out as without it.
        if rows == nil, traced?.trace != nil {
            geometry = affine(outline: outline, frameWidth: frameWidth, frameHeight: frameHeight, side: side,
                              settings: settings, resolution: resolution, calibration: calibration, front: front,
                              rotation: rotation, textAngle: textAngle)
        }
        geometry.rows = rows
        geometry.dewarp = result
        geometry.turnedInFeed = turned
        return geometry
    }

    /// The affine part of `plan`: deskew, shear, scales, crop, and the
    /// orientation.
    static func affine(outline: SheetOutline?, frameWidth: Int, frameHeight: Int, side: Side,
                       settings: Settings.Page, resolution: Int, calibration: GeometryCalibration,
                       front: SheetSize?, rotation: Int, textAngle: Double?, sideTrace: Dewarp.SideTrace? = nil) -> PageGeometry {
        var notes: [String] = []
        let w = Double(frameWidth), h = Double(frameHeight)
        let pixelsPerMM = Double(resolution) / 25.4

        // The angle θ and the shear.
        var theta = 0.0
        var shear = 0.0
        var source = "none"
        if settings.deskew != .off {
            shear = calibration.shear(side)
            let sides = [SheetOutline.Edge.left, .right].compactMap { outline?.angle($0) }
            let ends = [SheetOutline.Edge.top, .bottom].compactMap { outline?.angle($0) }
            if settings.deskew == .text, let textAngle {
                theta = textAngle
                source = "text lines"
            } else if let sideTrace {
                theta = sideTrace.angle + shear
                source = sideTrace.edges.count == 2 ? "side edges" : "one side edge"
            } else if !sides.isEmpty {
                // The side edges show θ + φ, where φ = -shear.
                theta = median(sides) + shear
                source = sides.count == 2 ? "side edges" : "one side edge"
            } else if !ends.isEmpty {
                theta = median(ends)
                source = ends.count == 2 ? "top and bottom edges" : (outline?.edges[.top] != nil ? "top edge" : "bottom edge")
            } else if let textAngle {
                theta = textAngle
                source = "text lines (no sheet edge found)"
            } else {
                notes.append("no sheet edge and no clear text lines found, so the page is not deskewed")
            }
            if settings.deskew == .text, textAngle == nil, source != "none" {
                notes.append("no clear text lines, so the page is deskewed by its edges")
            }
            if abs(theta) > maxAngle {
                notes.append(String(format: "the sheet edges give an angle of %.1f°, too large to trust; not deskewed", theta))
                theta = 0
                source = "none"
            }
        }
        let rotate = Matrix2.rotation(degrees: theta)
        let phi = -shear * .pi / 180
        let shearMatrix = Matrix2(a: 1, b: -tan(phi), c: 0, d: 1)
        // The scanned width over the true width, across the feed only.
        let cross = Matrix2(a: calibration.crossScale, b: 0, c: 0, d: 1)
        let toImage = cross * shearMatrix * rotate  // without the feed scale
        let toSheet = toImage.inverse

        // Crop off: the whole frame, deskewed about its center.
        guard settings.crop, let outline else {
            if settings.crop { notes.append("no backing visible around the sheet, so the page is not cropped") }
            return finish(width: frameWidth, height: frameHeight, center: SIMD2(w / 2, h / 2), map: toImage,
                          sheet: nil, rotation: rotation, angle: theta, angleSource: source, feedScale: 1,
                          snapped: nil, sheetSize: nil, notes: notes)
        }

        // The sheet's extents in sheet coordinates (feed scale 1), from the
        // fitted edges at the middle of the frame, or the frame border where
        // an edge is not visible.
        func sheetPoint(_ x: Double, _ y: Double) -> SIMD2<Double> { toSheet * SIMD2(x, y) }
        let midY = h / 2, midX = w / 2
        let left = sheetPoint(outline.edges[.left].map { $0.value(at: midY) } ?? 0, midY).x
        let right = sheetPoint(outline.edges[.right].map { $0.value(at: midY) + 1 } ?? w, midY).x
        let bottom = sheetPoint(midX, outline.edges[.bottom].map { $0.value(at: midX) + 1 } ?? h).y
        var top: Double
        if let line = outline.edges[.top] {
            top = sheetPoint(midX, line.value(at: midX)).y
        } else {
            // The frame starts where the sheet's leading corner reaches the
            // line: the higher top corner is at y = 0.
            let corners = [left, right].map { u in (toImage * SIMD2(u, 0)).y }
            top = -corners.min()! / toImage.d
        }
        let measuredWidth = right - left
        var measuredLength = bottom - top
        // The outermost extent of each edge, so that the crop takes nothing
        // of the sheet where an edge is not straight or not square to the
        // others (a worn card, a bowed end, the shear): from the edge's
        // points, all but the outermost 3 percent, which may be dust, or
        // without points from the fitted line at the corners.
        let ends = (top: outline.edges[.top]?.value(at: midX) ?? 0,
                    bottom: outline.edges[.bottom].map { $0.value(at: midX) + 1 } ?? h,
                    left: outline.edges[.left]?.value(at: midY) ?? 0,
                    right: outline.edges[.right].map { $0.value(at: midY) + 1 } ?? w)
        func extent(_ edge: SheetOutline.Edge, _ line: EdgeLine) -> Double {
            let outward = edge == .right || edge == .bottom
            let pad = outward ? 1.0 : 0
            func project(_ t: Double, _ position: Double) -> Double {
                edge == .left || edge == .right ? sheetPoint(position + pad, t).x : sheetPoint(t, position + pad).y
            }
            let values = line.points.isEmpty
                ? (edge == .left || edge == .right ? [ends.top, ends.bottom] : [ends.left, ends.right]).map { project($0, line.value(at: $0)) }
                : line.points.map { project($0.x, $0.y) }.sorted()
            return line.points.isEmpty
                ? (outward ? values.max()! : values.min()!)
                : values[Int((outward ? 0.97 : 0.03) * Double(values.count - 1))]
        }
        var outer = (left: left, right: right, top: top, bottom: bottom)
        if let line = outline.edges[.left] { outer.left = min(left, extent(.left, line)) }
        if let line = outline.edges[.right] { outer.right = max(right, extent(.right, line)) }
        if let line = outline.edges[.top] { outer.top = min(top, extent(.top, line)) }
        if let line = outline.edges[.bottom] { outer.bottom = max(bottom, extent(.bottom, line)) }
        let outerWidth = outer.right - outer.left
        let outerLength = outer.bottom - outer.top
        let centerU = (outer.left + outer.right) / 2

        // Size and feed scale.
        var outWidth = Int(measuredWidth.rounded())
        var outHeight = Int(measuredLength.rounded())
        var feedScale = calibration.feedScale ?? 1
        var snapped: String?
        var anchorBottom = false
        if side == .back, let front {
            // The back takes the front's size and feed scale, placed from its
            // own bottom edge and sides.
            outWidth = front.width
            outHeight = front.height
            feedScale = front.feedScale
            measuredLength = Double(front.height) * feedScale
            anchorBottom = true
        } else {
            // A fixed page.size is the last step (PageCanvas), after the
            // page is analyzed: the geometry is that of "auto".
            do {
                let widthMM = measuredWidth / pixelsPerMM
                let lengthMM = measuredLength / pixelsPerMM
                // Each size either way round: a sheet fed sideways snaps
                // too, and the feed scale stays along the feed.
                let tolerance = settings.snapTolerance.millimeters
                let candidates = settings.snap.flatMap { size in
                    [(size: size, across: size.width.millimeters, along: size.height.millimeters, sideways: false),
                     (size: size, across: size.height.millimeters, along: size.width.millimeters, sideways: true)]
                }.filter { abs($0.across - widthMM) <= tolerance && abs($0.along - lengthMM) <= tolerance }
                if let best = candidates.min(by: {
                    abs($0.across - widthMM) + abs($0.along - lengthMM) < abs($1.across - widthMM) + abs($1.along - lengthMM)
                }) {
                    snapped = best.size.description + (best.sideways ? " sideways" : "")
                    outWidth = Int((best.across * pixelsPerMM).rounded())
                    outHeight = Int((best.along * pixelsPerMM).rounded())
                    // The sheet's length fills the page; where an end is
                    // not square, the outermost point does.
                    feedScale = max(measuredLength, outerLength) / Double(outHeight)
                } else {
                    outWidth = Int(outerWidth.rounded())
                    outHeight = Int((outerLength / feedScale).rounded())
                }
            }
            if side == .back && outline.edges[.top] == nil {
                anchorBottom = true
            }
        }

        // The output's center in sheet coordinates (feed scale 1).
        let centerV = anchorBottom ? outer.bottom - Double(outHeight) * feedScale / 2 : (outer.top + outer.bottom) / 2
        let center = toImage * SIMD2(centerU, centerV)
        let scale = Matrix2(a: 1, b: 0, c: 0, d: feedScale)
        let map = scale * toImage
        // The sheet within the output, in output pixels before the rotation.
        let sheetTop = anchorBottom ? Double(outHeight) - outerLength / feedScale
            : (Double(outHeight) - max(measuredLength, outerLength) / feedScale) / 2
        // Inset by a pixel, so that the interpolation does not reach the
        // half-shadowed pixels at the edge.
        let inset = 1.0
        let sheetRect = (
            x0: (Double(outWidth) - outerWidth) / 2 + inset,
            y0: max(0, sheetTop) + inset,
            x1: (Double(outWidth) + outerWidth) / 2 - inset,
            y1: (anchorBottom ? Double(outHeight) : (Double(outHeight) + max(measuredLength, outerLength) / feedScale) / 2) - inset
        )
        var geometry = finish(width: outWidth, height: outHeight, center: center, map: map, sheet: sheetRect,
                              rotation: rotation, angle: theta, angleSource: source, feedScale: feedScale, snapped: snapped,
                              sheetSize: SheetSize(width: outWidth, height: outHeight, feedScale: feedScale), notes: notes)
        if !(side == .back && front != nil) {
            geometry.measured = (measuredWidth / pixelsPerMM, measuredLength / (calibration.feedScale ?? 1) / pixelsPerMM)
        }
        geometry.boundary = SheetBoundary(outline)
        return geometry
    }

    /// Composes the map from upright output pixels to the frame: the
    /// orientation, then the sheet's offset from the output center, then
    /// `map` about `center`.
    private static func finish(width: Int, height: Int, center: SIMD2<Double>, map: Matrix2,
                               sheet: (x0: Double, y0: Double, x1: Double, y1: Double)?, rotation: Int,
                               angle: Double, angleSource: String, feedScale: Double, snapped: String?,
                               sheetSize: SheetSize?, notes: [String]) -> PageGeometry {
        let w = Double(width), h = Double(height)
        // From the rotated output (x, y) to the unrotated page (a, b):
        // (a, b) = base + x * ex + y * ey.
        let quarter = ((rotation % 360) + 360) % 360
        let (base, ex, ey): (SIMD2<Double>, SIMD2<Double>, SIMD2<Double>) = switch quarter {
        case 90: (SIMD2(0, h), SIMD2(0, -1), SIMD2(1, 0))
        case 180: (SIMD2(w, h), SIMD2(-1, 0), SIMD2(0, -1))
        case 270: (SIMD2(w, 0), SIMD2(0, 1), SIMD2(-1, 0))
        default: (SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1))
        }
        // The unrotated page position (a, b) maps to the frame at
        // center + map * ((a, b) - (w/2, h/2)).
        let origin = center + map * (base - SIMD2(w / 2, h / 2))
        let dx = map * ex
        let dy = map * ey
        // The sheet rectangle in rotated output pixels.
        var rotatedSheet: (x0: Double, y0: Double, x1: Double, y1: Double)?
        if let sheet {
            // Invert (a, b) = base + x ex + y ey for the two corners.
            let inverse = Matrix2(a: ex.x, b: ey.x, c: ex.y, d: ey.y).inverse
            let p = inverse * (SIMD2(sheet.x0, sheet.y0) - base)
            let q = inverse * (SIMD2(sheet.x1, sheet.y1) - base)
            rotatedSheet = (min(p.x, q.x), min(p.y, q.y), max(p.x, q.x), max(p.y, q.y))
        }
        let rotated = quarter == 90 || quarter == 270
        return PageGeometry(width: rotated ? height : width, height: rotated ? width : height,
                            origin: origin, dx: dx, dy: dy, sheet: rotatedSheet, angle: angle,
                            angleSource: angleSource, feedScale: feedScale, snapped: snapped,
                            sheetSize: sheetSize, notes: notes)
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let n = sorted.count
        return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2
    }
}
