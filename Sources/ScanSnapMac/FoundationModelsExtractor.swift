// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import FoundationModels
import NaturalLanguage
import ScanSnapCore

/// The system language model, on this Mac. Only `SystemLanguageModel` is
/// used, never a model in Apple's cloud. Sampling is greedy, so the same
/// document and folder give the same answer.
public struct FoundationModelsExtractor: NameExtractor {
    /// The most tokens of document text sent.
    public var textTokens: Int

    public init(textTokens: Int = 3000) {
        self.textTokens = textTokens
    }

    public func prewarm() {
        guard case .available = SystemLanguageModel.default.availability else { return }
        LanguageModelSession(model: SystemLanguageModel.default).prewarm()
    }

    /// Why the model cannot answer, or nil when it can.
    public static var unavailability: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.appleIntelligenceNotEnabled): "Apple Intelligence is turned off"
        case .unavailable(.deviceNotEligible): "this Mac cannot run the system language model"
        case .unavailable(.modelNotReady): "the system language model is not ready yet (downloading)"
        case let .unavailable(reason): "the system language model is unavailable (\(reason))"
        }
    }

    public func answer(_ request: NamingRequest, timeout: Double) async -> ExtractorResult {
        let start = Date()
        if let reason = Self.unavailability { return ExtractorResult(answer: nil, path: .none(reason), seconds: 0) }
        // Bounded so that a model that never answers cannot hold the save:
        // a task group would wait for the request however long it takes.
        let answer = await Deadline.run(seconds: timeout) { () async -> ExtractorResult in
            do {
                return try await ask(request, start: start)
            } catch {
                return ExtractorResult(answer: nil, path: .none("\(error)"), seconds: Date().timeIntervalSince(start))
            }
        }
        return answer ?? ExtractorResult(answer: nil, path: .none(String(format: "no answer within %.0f s", timeout)),
                                         seconds: timeout)
    }

    private func ask(_ request: NamingRequest, start: Date) async throws -> ExtractorResult {
        var request = request
        let model = SystemLanguageModel.default
        // The text is cut at a line until it fits its share of the context.
        let full = request.text.text.count
        var tokens = try await model.tokenCount(for: Prompt(request.text.text))
        while tokens > textTokens, request.text.text.count > 200 {
            let target = Int(Double(request.text.text.count) * Double(textTokens) / Double(tokens) * 0.95)
            request.text = request.text.cut(to: max(200, target))
            tokens = try await model.tokenCount(for: Prompt(request.text.text))
        }
        let cut = full - request.text.text.count
        request.language = request.language ?? Self.language(of: request.text.text, among: request.languages)
        let options = GenerationOptions(samplingMode: .greedy)
        do {
            let session = LanguageModelSession(model: model, instructions: request.instructions)
            let response = try await session.respond(to: request.prompt(plain: false), schema: try schema(request),
                                                     options: options)
            var answer = NameAnswer()
            for key in request.keys {
                answer[key] = try? response.content.value(String.self, forProperty: key)
            }
            return ExtractorResult(answer: answer, path: .guided, seconds: Date().timeIntervalSince(start), cut: cut)
        } catch where Self.isRefusal(error) {
            // Apple's content filter refuses structured answers for some
            // letters (insurance, health); a plain answer is allowed with
            // the permissive setting, which applies to plain text only.
            let permissive = SystemLanguageModel(guardrails: .permissiveContentTransformations)
            let session = LanguageModelSession(model: permissive, instructions: request.instructions)
            do {
                let response = try await session.respond(to: request.prompt(plain: true), options: options)
                let answer = NameAnswer.parsePlain(response.content)
                return ExtractorResult(answer: answer, path: .plain(complete: answer.isComplete(asking: request.keys)),
                                       seconds: Date().timeIntervalSince(start), cut: cut)
            } catch where Self.isRefusal(error) {
                return ExtractorResult(answer: nil, path: .none("the content filter refused both answers"),
                                       seconds: Date().timeIntervalSince(start), cut: cut)
            }
        }
    }

    /// The text's language by its English name, when NaturalLanguage is
    /// sure of it (probability at least `sureness`). A few misread glyphs
    /// in another script do not move it. `among` (BCP 47 tags, such as
    /// `ocr.languages`) limits the choice; empty allows any language.
    static func language(of text: String, among tags: [String] = [], sureness: Double = 0.8) -> String? {
        let recognizer = NLLanguageRecognizer()
        let constraints = tags.compactMap { Locale.Language(identifier: $0).languageCode?.identifier }.map(NLLanguage.init(rawValue:))
        if !constraints.isEmpty { recognizer.languageConstraints = constraints }
        recognizer.processString(text)
        guard let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first,
              probability >= sureness, language != .undetermined else { return nil }
        return Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue)
    }

    /// Whether the content filter (or the model) declined to answer.
    static func isRefusal(_ error: any Error) -> Bool {
        guard let error = error as? LanguageModelError else { return false }
        switch error {
        case .guardrailViolation, .refusal: return true
        default: return false
        }
    }

    private func schema(_ request: NamingRequest) throws -> GenerationSchema {
        func choice(_ name: String, _ values: [String]) -> DynamicGenerationSchema {
            DynamicGenerationSchema(name: name, anyOf: values)
        }
        let properties: [DynamicGenerationSchema.Property] = [
            .init(name: "title", schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "sender", schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "kind", schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "date", schema: choice("date", request.dateChoices)),
        ]
        return try GenerationSchema(root: DynamicGenerationSchema(name: "DocumentName", properties: properties),
                                    dependencies: [])
    }
}
