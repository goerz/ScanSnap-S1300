// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import NaturalLanguage

/// Apple's English word list (the vocabulary of `NLEmbedding`), on the
/// device, for telling ordinary words from misread formulas.
public final class WordList: @unchecked Sendable {
    private let embedding: NLEmbedding?
    private let lock = NSLock()

    /// The English list, loaded on first use.
    public static let english = WordList()

    public init(language: NLLanguage = .english) {
        embedding = NLEmbedding.wordEmbedding(for: language)
    }

    /// Whether the list is there; without it, only long tokens count as words.
    public var isAvailable: Bool { embedding != nil }

    public func contains(_ word: String) -> Bool {
        lock.withLock { embedding?.contains(word.lowercased()) ?? false }
    }
}
