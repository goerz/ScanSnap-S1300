// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The form that the names in a folder share, found by pattern matching:
/// where the date stands and in which format, what separates it from the
/// rest, what separates the words, and how they are capitalized. Each
/// property is settled on its own, when at least `share` of at least
/// `minimum` names that show it agree; nil means the folder does not
/// settle it.
public struct NameConvention: Equatable, Sendable {
    public enum DatePosition: String, Sendable {
        case start, end, none
    }

    public enum Capitalization: String, Sendable {
        /// all words in lowercase
        case lower
        /// ALL WORDS IN CAPITALS
        case upper
        /// Every Word Capitalized, short function words aside
        case title
        /// Only the first word capitalized, the rest as written
        case sentence
    }

    /// The names examined (those with the extension, less the fallback's).
    public var names: Int
    public var datePosition: DatePosition?
    /// A strftime format from `dateFormats`.
    public var dateFormat: String?
    /// What stands between the date and the rest.
    public var dateSeparator: String?
    /// What stands between the words of the rest; "" for CamelCase.
    public var wordSeparator: String?
    public var capitalization: Capitalization?

    public static let share = 0.7
    public static let minimum = 5

    public init(names: Int, datePosition: DatePosition? = nil, dateFormat: String? = nil, dateSeparator: String? = nil,
                wordSeparator: String? = nil, capitalization: Capitalization? = nil) {
        self.names = names
        self.datePosition = datePosition
        self.dateFormat = dateFormat
        self.dateSeparator = dateSeparator
        self.wordSeparator = wordSeparator
        self.capitalization = capitalization
    }

    /// Whether the folder settles anything.
    public var isEmpty: Bool {
        datePosition == nil && dateFormat == nil && dateSeparator == nil && wordSeparator == nil && capitalization == nil
    }

    /// The date formats recognized in names, the more specific first: the
    /// strftime format and the order of year, month, and day in its digits.
    static let dateFormats: [(format: String, pattern: String, order: [Character])] = [
        ("%Y-%m-%d", #"(\d{4})-(\d{2})-(\d{2})"#, ["Y", "m", "d"]),
        ("%Y_%m_%d", #"(\d{4})_(\d{2})_(\d{2})"#, ["Y", "m", "d"]),
        ("%Y.%m.%d", #"(\d{4})\.(\d{2})\.(\d{2})"#, ["Y", "m", "d"]),
        ("%Y%m%d", #"(\d{4})(\d{2})(\d{2})"#, ["Y", "m", "d"]),
        ("%d.%m.%Y", #"(\d{2})\.(\d{2})\.(\d{4})"#, ["d", "m", "Y"]),
        ("%m-%d-%Y", #"(\d{2})-(\d{2})-(\d{4})"#, ["m", "d", "Y"]),
        ("%d-%m-%Y", #"(\d{2})-(\d{2})-(\d{4})"#, ["d", "m", "Y"]),
        ("%Y-%m", #"(\d{4})-(\d{2})"#, ["Y", "m"]),
    ]

    /// Short words that title case leaves in lowercase.
    static let minorWords: Set<String> = [
        "a", "an", "and", "as", "at", "by", "for", "from", "in", "of", "on", "or", "the", "to", "vs", "via", "with",
        "der", "die", "das", "den", "dem", "des", "und", "von", "vom", "zum", "zur", "im", "am", "an", "für", "mit",
        "de", "la", "le", "les", "du", "et", "y", "el",
    ]

    /// The convention of `stems` (file names without their extension).
    /// Names in the form of `fallback` (rendered with `dateFormat` and
    /// `timeFormat`) are left out.
    public static func detect(_ stems: [String], fallback: NameTemplate, dateFormat: String,
                              timeFormat: String) -> NameConvention {
        let excluded = fallbackPattern(fallback, dateFormat: dateFormat, timeFormat: timeFormat)
        let names = stems.filter { stem in excluded.map { stem.wholeMatch(of: $0) == nil } ?? true }
        var result = NameConvention(names: names.count)
        guard names.count >= minimum else { return result }

        // Where the date stands.
        let parsed = names.map(parse)
        result.datePosition = settled(parsed.map { [$0.position.rawValue] }).flatMap(DatePosition.init)

        // Its format and separator, among the names with a date there.
        let dated = parsed.filter { $0.position != .none && $0.position == result.datePosition }
        if result.datePosition != nil && result.datePosition != DatePosition.none {
            let formats = settled(dated.map(\.formats), order: dateFormats.map(\.format))
            result.dateFormat = formats
            result.dateSeparator = settled(dated.filter { !$0.rest.isEmpty }.map { [$0.separator] })
        }

        // The words of the rest.
        let rests = (result.datePosition == nil ? parsed : parsed.filter { $0.position == result.datePosition }).map(\.rest)
        result.wordSeparator = settled(rests.compactMap { wordSeparator(of: $0).map { [$0] } })
        result.capitalization = settled(rests.compactMap { rest -> [String]? in
            let classes = capitalization(of: words(of: rest)).map(\.rawValue)
            return classes.isEmpty ? nil : classes
        }, order: [Capitalization.title, .sentence, .lower, .upper].map(\.rawValue)).flatMap(Capitalization.init)
        return result
    }

    /// The value that at least `share` of at least `minimum` entries
    /// allow, where each entry lists the values it allows; with several,
    /// the most frequent, and among equals the first in `order`.
    static func settled(_ entries: [[String]], order: [String] = []) -> String? {
        guard entries.count >= minimum else { return nil }
        var counts: [String: Int] = [:]
        for entry in entries {
            for value in Set(entry) { counts[value, default: 0] += 1 }
        }
        let needed = share * Double(entries.count)
        let passing = counts.filter { Double($0.value) >= needed - 1e-9 }
        guard let most = passing.values.max() else { return nil }
        let best = passing.filter { $0.value == most }.keys
        return order.first(where: best.contains) ?? best.sorted().first
    }

    struct Parsed {
        var position: DatePosition
        /// The formats the date matches (several where it is ambiguous).
        var formats: [String]
        var separator: String
        var rest: String
    }

    /// Splits a name into its date (at the start or the end), the
    /// separator next to it, and the rest.
    static func parse(_ stem: String) -> Parsed {
        for position in [DatePosition.start, .end] {
            var matches: [(format: String, length: Int)] = []
            for format in dateFormats {
                // Not part of a longer number (Swift's Regex has no lookbehind,
                // so the end's left side is checked by hand).
                let regex = try! Regex(position == .start ? "^" + format.pattern + #"(?!\d)"# : format.pattern + "$")
                guard let match = stem.firstMatch(of: regex), valid(match, order: format.order) else { continue }
                if position == .end, match.range.lowerBound > stem.startIndex,
                   stem[stem.index(before: match.range.lowerBound)].isNumber { continue }
                matches.append((format.format, stem.distance(from: match.range.lowerBound, to: match.range.upperBound)))
            }
            // The longest date wins (2026-12-03 is not the month 2026-12).
            guard let longest = matches.map(\.length).max() else { continue }
            let formats = matches.filter { $0.length == longest }.map(\.format)
            if position == .start {
                let after = stem.dropFirst(longest)
                let separator = after.prefix { !$0.isLetter && !$0.isNumber }
                return Parsed(position: .start, formats: formats, separator: String(separator),
                              rest: String(after.dropFirst(separator.count)))
            } else {
                let before = stem.dropLast(longest)
                let separator = String(before.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
                return Parsed(position: .end, formats: formats, separator: separator,
                              rest: String(before.dropLast(separator.count)))
            }
        }
        return Parsed(position: .none, formats: [], separator: "", rest: stem)
    }

    static func valid(_ match: Regex<AnyRegexOutput>.Match, order: [Character]) -> Bool {
        var parts: [Character: Int] = [:]
        for (index, kind) in order.enumerated() {
            guard let substring = match.output[index + 1].substring, let value = Int(substring) else { return false }
            parts[kind] = value
        }
        guard let year = parts["Y"], (1900...2100).contains(year), let month = parts["m"], (1...12).contains(month)
        else { return false }
        if let day = parts["d"], !(1...31).contains(day) { return false }
        return true
    }

    /// The separator between the words of `rest`: the most frequent of
    /// space, "_", "-", "."; "" for CamelCase; nil for a single word.
    static func wordSeparator(of rest: String) -> String? {
        let candidates = [" ", "_", "-", "."]
        let counts = candidates.map { c in (c, rest.filter { String($0) == c }.count) }.filter { $0.1 > 0 }
        if let best = counts.max(by: { $0.1 < $1.1 }) { return best.0 }
        let characters = Array(rest)
        let camel = zip(characters, characters.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
        return camel ? "" : nil
    }

    /// The words of `rest`: split at separators and at CamelCase.
    static func words(of rest: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previous: Character?
        for c in rest {
            if !c.isLetter && !c.isNumber && c != "'" {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else if c.isUppercase, let previous, previous.isLowercase {
                words.append(current)
                current = String(c)
            } else {
                current.append(c)
            }
            previous = c
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// The capitalizations a name's words are consistent with (empty when
    /// they have no letters or follow none).
    static func capitalization(of words: [String]) -> [Capitalization] {
        let lettered = words.filter { $0.first?.isLetter ?? false }
        guard let first = lettered.first else { return [] }
        let others = lettered.dropFirst().filter { !minorWords.contains($0.lowercased()) }
        if lettered.allSatisfy({ $0 == $0.lowercased() }) { return [.lower] }
        let multiLetter = lettered.filter { $0.filter(\.isLetter).count > 1 }
        if !multiLetter.isEmpty && lettered.allSatisfy({ $0 == $0.uppercased() }) { return [.upper] }
        guard first.first!.isUppercase else { return [] }
        if others.isEmpty { return [.title, .sentence] }
        if others.allSatisfy({ $0.first!.isUppercase }) { return [.title] }
        if others.contains(where: { $0.first!.isLowercase }) { return [.sentence] }
        return []
    }

    /// A regex for names in the form of `template`, or nil.
    static func fallbackPattern(_ template: NameTemplate, dateFormat: String, timeFormat: String) -> Regex<AnyRegexOutput>? {
        var pattern = ""
        for part in template.parts {
            switch part {
            case let .literal(text):
                pattern += NSRegularExpression.escapedPattern(for: text)
            case let .field(field, format):
                switch field {
                case .date, .scan_date: pattern += strftimePattern(format ?? dateFormat)
                case .scan_time: pattern += strftimePattern(format ?? timeFormat)
                case .pages, .n, .folder_year: pattern += #"\d+"#
                case .title, .sender, .kind, .profile: pattern += ".+?"
                }
            }
        }
        // A counter for a collision may follow.
        return try? Regex(pattern + #"(?:[ _-]\d+)?"#)
    }

    /// A regex for what `format` renders: digits for numeric fields, letters
    /// for names, the rest literally.
    static func strftimePattern(_ format: String) -> String {
        var pattern = ""
        var percent = false
        for c in format {
            if percent {
                switch c {
                case "Y": pattern += #"\d{4}"#
                case "y", "m", "d", "H", "M", "S", "I", "e", "j": pattern += #"\d{1,3}"#
                case "b", "B", "a", "A", "p": pattern += #"\p{L}+"#
                case "%": pattern += "%"
                default: pattern += ".+?"
                }
                percent = false
            } else if c == "%" {
                percent = true
            } else {
                pattern += NSRegularExpression.escapedPattern(for: String(c))
            }
        }
        return pattern
    }

    /// What `-v` says about the form, such as "date first as 2026-12-03,
    /// words joined by _".
    public func describe(example date: Date, builder: NameBuilder) -> String {
        var parts: [String] = []
        switch datePosition {
        case .start?, .end?:
            let shown = dateFormat.map { builder.strftime($0, date) } ?? "in the profile's format"
            parts.append("date \(datePosition == .start ? "first" : "last") as \(shown)")
            if let dateSeparator { parts.append("date joined by \(Self.shown(dateSeparator))") }
        case DatePosition.none?:
            parts.append("no date")
        case nil:
            if let dateFormat { parts.append("dates as \(builder.strftime(dateFormat, date))") }
        }
        if let wordSeparator { parts.append("words joined by \(Self.shown(wordSeparator))") }
        if let capitalization {
            let shown = switch capitalization {
            case .lower: "lowercase"
            case .upper: "capitals"
            case .title: "words capitalized"
            case .sentence: "first word capitalized"
            }
            parts.append(shown)
        }
        return parts.joined(separator: ", ")
    }

    static func shown(_ separator: String) -> String {
        switch separator {
        case "": "nothing (CamelCase)"
        case " ": "spaces"
        default: separator
        }
    }
}
