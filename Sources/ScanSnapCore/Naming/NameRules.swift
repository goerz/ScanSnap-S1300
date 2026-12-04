// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// One of the user's naming rules (`names.toml`): the phrases that identify
/// a document, where the rule applies, and what such a document is called.
public struct NameRule: Sendable, Equatable {
    /// The rule's place in the file, counted from 1.
    public var number: Int
    /// The phrases, as written.
    public var match: [String]
    /// `in`, as written.
    public var folder: String?
    public var template: NameTemplate
    /// The phrases in the form they are compared in.
    let phrases: [[Unicode.Scalar]]

    public init(number: Int, match: [String], folder: String? = nil, template: NameTemplate) {
        self.number = number
        self.match = match
        self.folder = folder
        self.template = template
        phrases = match.map { Array(NameRules.normalized($0).unicodeScalars) }
    }

    /// Whether the rule may apply to documents saved in `directory`: it
    /// has no `in`, or `directory` is that folder or lies below it.
    public func applies(to directory: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard let folder else { return true }
        var pattern = folder
        if pattern == "~" || pattern.hasPrefix("~/") { pattern = home.path + pattern.dropFirst() }
        let wanted = pattern.split(separator: "/").map(String.init).filter { $0 != "." }
        let actual = directory.standardizedFileURL.path.split(separator: "/").map(String.init)
        guard actual.count >= wanted.count else { return false }
        // Case as written; a * stands for one folder name or a part of one.
        return zip(wanted, actual).allSatisfy { fnmatch($0, $1, 0) == 0 }
    }

    /// Whether every phrase occurs in `text` (normalized by
    /// `NameRules.normalized`), allowing one wrong, missing, or extra
    /// character for every eight characters of a phrase.
    public func matches(normalized text: [Unicode.Scalar]) -> Bool {
        phrases.allSatisfy { NameRules.contains($0, in: text, errors: $0.count / 8) }
    }

    /// The phrases that occur in `text`, for `-v`.
    public func found(normalized text: [Unicode.Scalar]) -> [String] {
        zip(match, phrases).filter { NameRules.contains($0.1, in: text, errors: $0.1.count / 8) }.map(\.0)
    }
}

/// The user's naming rules, from `names.toml` in the configuration
/// directory (Docs/naming.md, "Rules").
public struct NameRules: Sendable, Equatable {
    public static let fileName = "names.toml"
    public var rules: [NameRule]

    public init(_ rules: [NameRule] = []) { self.rules = rules }

    public static func url(configDirectory: URL) -> URL { configDirectory.appending(path: fileName) }

    public struct LoadError: Error, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
    }

    /// The rules in `url`; none when there is no such file.
    public static func load(_ url: URL) throws(LoadError) -> NameRules {
        guard FileManager.default.fileExists(atPath: url.path) else { return NameRules() }
        let source: String
        do {
            source = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw LoadError(message: "\(url.path): cannot be read (\(error.localizedDescription))")
        }
        return try parse(source, file: url.path)
    }

    /// Rules from the text of a `names.toml`. An unknown key, an empty
    /// `match`, or an unknown field in a template is an error.
    public static func parse(_ source: String, file: String = fileName) throws(LoadError) -> NameRules {
        let table: [String: TOMLValue]
        do {
            table = try TOMLReader.parse(source)
        } catch {
            throw LoadError(message: "\(file): \(error.message)")
        }
        if let other = table.keys.sorted().first(where: { $0 != "rule" }) {
            throw LoadError(message: "\(file): unknown key \"\(other)\"; rules are written as [[rule]] tables")
        }
        guard let value = table["rule"] else { return NameRules() }
        guard case let .array(items) = value else {
            throw LoadError(message: "\(file): \"rule\" must be a list of [[rule]] tables")
        }
        var rules: [NameRule] = []
        for (index, item) in items.enumerated() {
            let number = index + 1
            func fail(_ message: String) -> LoadError { LoadError(message: "\(file): rule \(number): \(message)") }
            guard case let .table(rule) = item else { throw fail("not a table") }
            if let other = rule.keys.sorted().first(where: { !["match", "in", "template"].contains($0) }) {
                throw fail("unknown key \"\(other)\" (keys: match, in, template)")
            }
            guard case let .array(phrases)? = rule["match"] else { throw fail("\"match\" must be a list of phrases") }
            var match: [String] = []
            for phrase in phrases {
                guard case let .string(text) = phrase else { throw fail("\"match\" must be a list of phrases") }
                guard !normalized(text).isEmpty else { throw fail("the phrase \"\(text)\" has no letters or digits") }
                match.append(text)
            }
            guard !match.isEmpty else { throw fail("\"match\" is empty, so the rule would apply to every document") }
            var folder: String?
            if let value = rule["in"] {
                guard case let .string(text) = value, !text.isEmpty else { throw fail("\"in\" must be a folder path") }
                folder = text
            }
            guard case let .string(source)? = rule["template"] else { throw fail("\"template\" must be a string") }
            let template: NameTemplate
            do {
                template = try NameTemplate(parsing: source, rules: true)
            } catch {
                throw fail("template: \(error.message)")
            }
            rules.append(NameRule(number: number, match: match, folder: folder, template: template))
        }
        return NameRules(rules)
    }

    /// The rules that may apply to documents saved in `directory`.
    public func applicable(to directory: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [NameRule] {
        rules.filter { $0.applies(to: directory, home: home) }
    }

    /// Text in the form phrases are compared in: lower case, without
    /// accents (ß as ss), and only letters and digits, so that line breaks,
    /// spacing, and punctuation do not count.
    public static func normalized(_ text: String) -> String {
        let folded = text.lowercased().replacingOccurrences(of: "ß", with: "ss").decomposedStringWithCompatibilityMapping
        var out = String.UnicodeScalarView()
        for s in folded.unicodeScalars where s.properties.isAlphabetic || s.properties.numericType != nil {
            // Combining marks are alphabetic in part; accents go.
            if s.properties.generalCategory == .nonspacingMark || s.properties.generalCategory == .spacingMark { continue }
            out.append(s)
        }
        return String(out)
    }

    /// Whether `phrase` occurs in `text` with at most `errors` characters
    /// wrong, missing, or extra: the edit distance to the closest stretch of
    /// the text, by Sellers' algorithm (any start in the text is free).
    static func contains(_ phrase: [Unicode.Scalar], in text: [Unicode.Scalar], errors: Int) -> Bool {
        let m = phrase.count
        guard m > 0 else { return true }
        guard errors > 0 else {
            guard text.count >= m else { return false }
            for start in 0...(text.count - m) where text[start] == phrase[0] {
                if text[start..<(start + m)].elementsEqual(phrase) { return true }
            }
            return false
        }
        // column[i]: the fewest edits for phrase[0..<i] ending at the
        // current place in the text.
        var column = Array(0...m)
        for c in text {
            var diagonal = column[0]  // 0: a match may start anywhere
            for i in 1...m {
                let above = column[i]
                column[i] = min(above + 1, column[i - 1] + 1, diagonal + (phrase[i - 1] == c ? 0 : 1))
                diagonal = above
            }
            if column[m] <= errors { return true }
        }
        return false
    }

    /// The rule that names a document saved in `directory` whose first
    /// pages hold `text`: the first in the file's order that may apply there
    /// and whose phrases are all found. A rule with `{folder_year}` where no
    /// folder on the path is named for a year is skipped (and returned in
    /// `skipped`), and the next is tried.
    public func choose(directory: URL, text: String, home: URL = FileManager.default.homeDirectoryForCurrentUser)
        -> (rule: NameRule?, skipped: [NameRule]) {
        let normalized = Array(Self.normalized(text).unicodeScalars)
        var skipped: [NameRule] = []
        for rule in rules where rule.applies(to: directory, home: home) && rule.matches(normalized: normalized) {
            if rule.template.fields.contains(.folder_year), Self.folderYear(directory) == nil {
                skipped.append(rule)
                continue
            }
            return (rule, skipped)
        }
        return (nil, skipped)
    }

    /// The year named by `directory` or its nearest parent named for a
    /// year (`2026`), for `{folder_year}`.
    public static func folderYear(_ directory: URL) -> Int? {
        for component in directory.standardizedFileURL.path.split(separator: "/").reversed() {
            if component.count == 4, component.allSatisfy(\.isASCII), let year = Int(component), (1900...2099).contains(year) {
                return year
            }
        }
        return nil
    }
}

extension DateCandidate {
    /// The date of a rule's name, by a fixed rule and not by the model: the
    /// first date in the upper third of the first page, else the first date
    /// on that page; nil for the scan date. A date found only on a later
    /// page is boilerplate (terms, instructions) more often than not.
    public static func ruleDate(_ dates: [DateCandidate], firstPage: Int) -> DateCandidate? {
        dates.first { $0.page == firstPage && $0.top } ?? dates.first { $0.page == firstPage }
    }
}
