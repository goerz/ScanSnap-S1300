// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// A file name template such as `"{date}_{title}"`.
public struct NameTemplate: Equatable, Sendable, CustomStringConvertible {
    public enum Field: String, CaseIterable, Sendable {
        case date, scan_date, scan_time, title, sender, kind, pages, profile, n

        /// Fields that are known without reading the document. `{date}` falls
        /// back to the scan date, so it is always known too.
        public var isAlwaysKnown: Bool {
            switch self {
            case .title, .sender, .kind: false
            default: true
            }
        }
    }

    public enum Part: Equatable, Sendable {
        case literal(String)
        case field(Field)
    }

    public let source: String
    public let parts: [Part]

    public var fields: [Field] {
        parts.compactMap { if case let .field(f) = $0 { f } else { nil } }
    }

    public var description: String { source }

    public struct ParseError: Error, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
    }

    /// Parses a template. A `{` starts a field, which must be one of
    /// `Field`, and `}` ends it. Neither brace may appear otherwise.
    public init(parsing source: String) throws(ParseError) {
        var parts: [Part] = []
        var literal = ""
        var index = source.startIndex
        while index < source.endIndex {
            let c = source[index]
            if c == "{" {
                guard let close = source[index...].firstIndex(of: "}") else {
                    throw ParseError(message: "unclosed \"{\"")
                }
                let name = String(source[source.index(after: index)..<close])
                guard let field = Field(rawValue: name) else {
                    let known = Field.allCases.map { "{\($0.rawValue)}" }.joined(separator: ", ")
                    throw ParseError(message: "unknown field \"{\(name)}\" (fields: \(known))")
                }
                if !literal.isEmpty { parts.append(.literal(literal)); literal = "" }
                parts.append(.field(field))
                index = source.index(after: close)
            } else if c == "}" {
                throw ParseError(message: "\"}\" without \"{\"")
            } else {
                literal.append(c)
                index = source.index(after: index)
            }
        }
        if !literal.isEmpty { parts.append(.literal(literal)) }
        if parts.contains(where: { if case let .literal(l) = $0 { l.contains("/") } else { false } }) {
            throw ParseError(message: "a name template cannot contain \"/\"")
        }
        guard !parts.isEmpty else { throw ParseError(message: "the template is empty") }
        self.source = source
        self.parts = parts
    }
}
