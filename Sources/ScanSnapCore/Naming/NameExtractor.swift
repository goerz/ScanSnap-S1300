// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// What fills a name's fields from a document: on macOS, the system
/// language model.
public protocol NameExtractor: Sendable {
    /// Loads what the first answer needs, so that it does not wait for it.
    func prewarm()

    /// The answer to `request`, within `timeout` seconds.
    func answer(_ request: NamingRequest, timeout: Double) async -> ExtractorResult
}

/// An extractor's answer and how it came about.
public struct ExtractorResult: Equatable, Sendable {
    public enum Path: Equatable, Sendable {
        /// A structured answer.
        case guided
        /// The content filter refused a structured answer; a plain one in
        /// the line format was parsed.
        case plain(complete: Bool)
        /// No answer: the model is unavailable, timed out, or failed.
        case none(String)
    }

    public var answer: NameAnswer?
    public var path: Path
    public var seconds: Double
    /// Characters of the document text left out to fit the model's context.
    public var cut: Int

    public init(answer: NameAnswer?, path: Path, seconds: Double, cut: Int = 0) {
        self.answer = answer
        self.path = path
        self.seconds = seconds
        self.cut = cut
    }

    /// For `-v`: which path answered.
    public var description: String {
        switch path {
        case .guided: String(format: "structured answer in %.1f s", seconds)
        case let .plain(complete): String(format: "plain answer%@ in %.1f s (structured refused by the content filter)",
                                          complete ? "" : ", lines missing", seconds)
        case let .none(reason): "no answer: " + reason
        }
    }
}
