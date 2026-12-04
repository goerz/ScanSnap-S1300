// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// What a crop of the page is: one formula alone, or a line of prose with
/// formulas in it.
public enum MathCropKind: String, Sendable {
    case formula
    case line
}

/// The answer of a reader for one crop.
public enum MathReading: Equatable, Sendable {
    /// The model's text: LaTeX for a formula, a line with LaTeX in it for a
    /// line.
    case text(String)
    /// The crop exceeded the model's context or was refused: worth one more
    /// try at another size (the token count of an image is not monotonic in
    /// its size).
    case retry(String)
    /// No answer.
    case failed(String)
}

/// Reads a gray crop of a page (`ocr.refine = "math"`). One reading per
/// crop; the caller handles the retry at another size.
public protocol MathReader: Sendable {
    func read(_ crop: RasterPage, as kind: MathCropKind) async -> MathReading
}

public enum MathRequests {
    public static let formulaInstructions = "You transcribe printed mathematical expressions from images into LaTeX. "
        + "Reply with the LaTeX code of the expression only, without dollar signs, explanations, or code fences."
    public static let formulaPrompt = "Transcribe the expression in this image as LaTeX."
    public static let lineInstructions = "You transcribe one line of printed scientific text from an image. Copy the words "
        + "exactly. Write every mathematical expression as LaTeX between dollar signs. Reply with the line only."
    public static let linePrompt = "Transcribe the line of text in this image."
    /// The answer is short; a longer one has run away.
    public static let maximumTokens = 200
    /// Extra white margin around a crop, in pixels.
    public static let margin = 8
    /// The size of the second try.
    public static let retryScale = 1.5

    /// The answer as the converter takes it: code fences and a leading
    /// "latex" tag removed.
    public static func cleaned(_ answer: String) -> String {
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = String(text.dropFirst(3))
            if text.lowercased().hasPrefix("latex") { text = String(text.dropFirst(5)) }
            if let end = text.range(of: "```", options: .backwards) { text = String(text[..<end.lowerBound]) }
        }
        for (open, close) in [("\\[", "\\]"), ("\\(", "\\)"), ("$$", "$$")]
        where text.hasPrefix(open) && text.hasSuffix(close) && text.count >= open.count + close.count {
            text = String(text.dropFirst(open.count).dropLast(close.count))
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension MathReader {
    /// One reading of `crop`, tried once more at `MathRequests.retryScale`
    /// times the size when the model refuses it or runs out of context.
    public func reading(_ crop: RasterPage, as kind: MathCropKind) async -> (reading: MathReading, retried: Bool) {
        let first = await read(crop, as: kind)
        guard case .retry = first else { return (first, false) }
        return (await read(crop.grayScaled(by: MathRequests.retryScale), as: kind), true)
    }
}

extension RasterPage {
    /// The page as gray, scaled by `factor` with bilinear interpolation.
    public func grayScaled(by factor: Double) -> RasterPage {
        let gray = kind == .gray ? self : toGray()
        guard gray.kind == .gray else { return self }
        let w = max(1, Int((Double(width) * factor).rounded())), h = max(1, Int((Double(height) * factor).rounded()))
        var out = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h {
            let sy = min(Double(height - 1), max(0, (Double(y) + 0.5) / factor - 0.5))
            let y0 = Int(sy), y1 = min(height - 1, y0 + 1), fy = sy - Double(y0)
            for x in 0..<w {
                let sx = min(Double(width - 1), max(0, (Double(x) + 0.5) / factor - 0.5))
                let x0 = Int(sx), x1 = min(width - 1, x0 + 1), fx = sx - Double(x0)
                func p(_ x: Int, _ y: Int) -> Double { Double(gray.pixels[y * width + x]) }
                let top = p(x0, y0) * (1 - fx) + p(x1, y0) * fx, bottom = p(x0, y1) * (1 - fx) + p(x1, y1) * fx
                out[y * w + x] = UInt8((top * (1 - fy) + bottom * fy).rounded())
            }
        }
        return RasterPage(kind: .gray, width: w, height: h, resolution: Int((Double(resolution) * factor).rounded()), pixels: out)
    }
}
