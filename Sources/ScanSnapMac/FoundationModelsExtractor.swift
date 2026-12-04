// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import FoundationModels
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
        do {
            return try await withThrowingTaskGroup(of: ExtractorResult.self) { group in
                group.addTask { try await ask(request, start: start) }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    return ExtractorResult(answer: nil, path: .none(String(format: "no answer within %.0f s", timeout)),
                                           seconds: timeout)
                }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
        } catch {
            return ExtractorResult(answer: nil, path: .none("\(error)"), seconds: Date().timeIntervalSince(start))
        }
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

    /// Whether the content filter (or the model) declined to answer: this
    /// SDK throws `LanguageModelError`, earlier ones
    /// `LanguageModelSession.GenerationError`.
    static func isRefusal(_ error: any Error) -> Bool {
        if let error = error as? LanguageModelError {
            switch error {
            case .guardrailViolation, .refusal: return true
            default: return false
            }
        }
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal: return true
            default: return false
            }
        }
        return false
    }

    private func schema(_ request: NamingRequest) throws -> GenerationSchema {
        func choice(_ name: String, _ values: [String]) -> DynamicGenerationSchema {
            DynamicGenerationSchema(name: name, anyOf: values)
        }
        var properties: [DynamicGenerationSchema.Property] = [
            .init(name: "title", schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "sender", schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "kind", schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "date", schema: choice("date", request.dateChoices)),
        ]
        if !request.families.isEmpty { properties.append(.init(name: "family", schema: choice("family", request.familyChoices))) }
        for kind in request.partKinds {
            properties.append(.init(name: kind.rawValue, schema: choice(kind.rawValue, request.choices(kind))))
        }
        return try GenerationSchema(root: DynamicGenerationSchema(name: "DocumentName", properties: properties),
                                    dependencies: [])
    }
}
