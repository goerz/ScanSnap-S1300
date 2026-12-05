// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-FileCopyrightText: 2026 Holger Krupp
// SPDX-License-Identifier: MIT
//
// The request setup and the vote of the lines are adapted from
// TextOrientationDetector.swift in holgerkrupp/Scan
// (https://github.com/holgerkrupp/Scan), MIT.

import CoreGraphics
import Foundation
import ScanSnapCore
import ScanSnapImaging
import Vision

/// The upright orientation from Vision's text lines (Docs/processing.md,
/// "Turning upright"): each recognized line votes with the direction from its
/// top-left to its top-right corner, weighted by confidence and length, and
/// the page turns only on a clear majority. Only the accurate recognizer
/// reports rotated lines; the fast one reads every page as upright.
public struct VisionOrientation: OrientationDetector {
    /// The winner needs this share of the votes.
    static let majority = 0.8
    static let minimumLines = 3

    public init() {}

    public func uprightRotation(_ page: RasterPage) -> Int? {
        guard page.kind != .mono, let image = page.cgImage else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return nil
        }
        var votes = [0.0, 0.0, 0.0, 0.0]
        var lines = 0
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            // Normalized coordinates with y up.
            let dx = (observation.topRight.x - observation.topLeft.x) * Double(image.width)
            let dy = (observation.topRight.y - observation.topLeft.y) * Double(image.height)
            let length = (dx * dx + dy * dy).squareRoot()
            // The text's direction counterclockwise in quarter turns; turning
            // the page that far clockwise makes it upright.
            let quarter = ((Int((atan2(dy, dx) / (.pi / 2)).rounded()) % 4) + 4) % 4
            votes[quarter] += Double(candidate.confidence) * length
            lines += 1
        }
        let total = votes.reduce(0, +)
        guard lines >= Self.minimumLines, total > 0,
              let best = votes.indices.max(by: { votes[$0] < votes[$1] }),
              votes[best] >= Self.majority * total
        else { return nil }
        return best * 90
    }
}
