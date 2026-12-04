// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import FoundationModels
import ScanSnapCore

/// Reads formulas with the system language model, on this Mac: the crop on
/// a white 8-bit gray canvas with a margin, in a fresh session with greedy
/// sampling. Only `SystemLanguageModel` is used.
public struct FoundationModelsMathReader: MathReader {
    public init() {}

    public static var unavailability: String? { FoundationModelsExtractor.unavailability }

    public func read(_ crop: RasterPage, as kind: MathCropKind) async -> MathReading {
        guard let image = Self.canvas(crop) else { return .failed("the crop could not be drawn") }
        let instructions = kind == .formula ? MathRequests.formulaInstructions : MathRequests.lineInstructions
        let question = kind == .formula ? MathRequests.formulaPrompt : MathRequests.linePrompt
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: MathRequests.maximumTokens)
        do {
            let response = try await session.respond(to: Prompt {
                question
                Attachment(image)
            }, options: options)
            return .text(response.content)
        } catch let error as LanguageModelError {
            switch error {
            case .contextSizeExceeded, .refusal, .guardrailViolation: return .retry("\(error)")
            default: return .failed("\(error)")
            }
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize, .refusal, .guardrailViolation: return .retry("\(error)")
            default: return .failed("\(error)")
            }
        } catch {
            return .failed("\(error)")
        }
    }

    /// The crop as gray, on white, with `MathRequests.margin` pixels more
    /// on each side.
    static func canvas(_ crop: RasterPage) -> CGImage? {
        let gray = crop.kind == .rgb ? crop.toGray() : crop
        guard gray.kind == .gray else { return nil }
        let m = MathRequests.margin
        let w = gray.width + 2 * m, h = gray.height + 2 * m
        var pixels = [UInt8](repeating: 255, count: w * h)
        for y in 0..<gray.height {
            for x in 0..<gray.width { pixels[(y + m) * w + x + m] = gray.pixels[y * gray.width + x] }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
