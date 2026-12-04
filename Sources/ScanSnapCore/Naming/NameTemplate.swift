// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// A file name template such as `"{date}_{title}"`.
public struct NameTemplate: Equatable, Sendable, CustomStringConvertible {
    public enum Field: String, CaseIterable, Sendable {
        case date, scan_date, scan_time, title, sender, kind, pages, profile, n
        /// The year of the destination folder or its nearest parent named
        /// for a year: in rules (names.toml) only.
        case folder_year

        /// The fields of `name.template` and `name.fallback`.
        public static var profileFields: [Field] { allCases.filter { $0 != .folder_year } }

        /// Fields that take a strftime format after a colon.
        public var isDate: Bool { self == .date || self == .scan_date || self == .scan_time }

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
        /// A field, with the date format given after a colon, if any.
        case field(Field, format: String?)
    }

    public let source: String
    public let parts: [Part]

    public var fields: [Field] {
        parts.compactMap { if case let .field(f, _) = $0 { f } else { nil } }
    }

    public var description: String { source }

    public struct ParseError: Error, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
    }

    /// Parses a template. A `{` starts a field, which must be one of
    /// `Field`, and `}` ends it; a date field may carry a strftime format
    /// after a colon (`{date:%Y-%m}`). Neither brace may appear otherwise.
    /// `{folder_year}` is known only with `rules`.
    public init(parsing source: String, rules: Bool = false) throws(ParseError) {
        var parts: [Part] = []
        var literal = ""
        var index = source.startIndex
        while index < source.endIndex {
            let c = source[index]
            if c == "{" {
                guard let close = source[index...].firstIndex(of: "}") else {
                    throw ParseError(message: "unclosed \"{\"")
                }
                let inner = String(source[source.index(after: index)..<close])
                let name = inner.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                let format = inner.contains(":") ? String(inner[inner.index(after: inner.firstIndex(of: ":")!)...]) : nil
                guard let field = Field(rawValue: name), rules || field != .folder_year else {
                    let known = (rules ? Field.allCases : Field.profileFields).map { "{\($0.rawValue)}" }.joined(separator: ", ")
                    let only = name == Field.folder_year.rawValue ? ", {folder_year} is for rules in names.toml" : ""
                    throw ParseError(message: "unknown field \"{\(name)}\" (fields: \(known)\(only))")
                }
                if let format {
                    guard field.isDate else { throw ParseError(message: "\"{\(inner)}\": only date fields take a format") }
                    guard !format.isEmpty else { throw ParseError(message: "\"{\(inner)}\": the format after the colon is empty") }
                    guard !format.contains("/") else { throw ParseError(message: "a name template cannot contain \"/\"") }
                }
                if !literal.isEmpty { parts.append(.literal(literal)); literal = "" }
                parts.append(.field(field, format: format))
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
