// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The date in a family's names: its parts, each rendered from a date the
/// way the members show it.
public struct DateSlot: Equatable, Sendable {
    public enum Language: String, Sendable { case english, german }
    public enum Case: String, Sendable { case capitalized, lower, upper }

    public enum Part: Equatable, Sendable {
        case year, month, day
        /// `Q3`: the letter as written, then the quarter's digit.
        case quarter(letter: String)
        case monthName(Language, abbreviated: Bool, Case)
        case literal(String)
    }

    public var parts: [Part]

    public init(_ parts: [Part]) { self.parts = parts }

    static let english = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                          "October", "November", "December"]
    static let german = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September",
                         "Oktober", "November", "Dezember"]
    static let englishShort = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    static let germanShort = ["Jan", "Feb", "Mär", "Apr", "Mai", "Jun", "Jul", "Aug", "Sep", "Okt", "Nov", "Dez"]

    /// The month (1 to 12), language, and whether abbreviated, of a month
    /// name; nil for other words. English wins where both languages agree.
    static func month(_ word: String) -> (month: Int, language: Language, abbreviated: Bool)? {
        let folded = word.lowercased()
        let tables: [([String], Language, Bool)] = [(english, .english, false), (german, .german, false),
                                                    (englishShort, .english, true), (germanShort, .german, true)]
        for (names, language, short) in tables {
            if let index = names.firstIndex(where: { $0.lowercased() == folded }) { return (index + 1, language, short) }
        }
        if folded == "sept" { return (9, .english, true) }
        if folded == "maerz" { return (3, .german, false) }
        return nil
    }

    /// The slot filled with `date` (in `calendar`'s time zone).
    public func render(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let year = c.year!, month = c.month!, day = c.day!
        return parts.map { part in
            switch part {
            case .year: String(format: "%04d", year)
            case .month: String(format: "%02d", month)
            case .day: String(format: "%02d", day)
            case let .quarter(letter): letter + String((month - 1) / 3 + 1)
            case let .monthName(language, abbreviated, style):
                {
                    let table = switch (language, abbreviated) {
                    case (.english, false): Self.english
                    case (.english, true): Self.englishShort
                    case (.german, false): Self.german
                    case (.german, true): Self.germanShort
                    }
                    let name = table[month - 1]
                    return switch style {
                    case .capitalized: name
                    case .lower: name.lowercased()
                    case .upper: name.uppercased()
                    }
                }()
            case let .literal(text): text
            }
        }.joined()
    }

    /// The shapes a date takes in names, the more specific first. Y is a
    /// year, m a month, d a day (two digits each but the year), N a month
    /// name, Q a quarter (Q1 to Q4); other characters stand for themselves.
    static let shapes = [
        // Where the year comes last, day and month may come in either order.
        "Y-m-d", "Y_m_d", "Y.m.d", "Ymd", "d.m.Y", "m-d-Y", "m_d_Y",
        "N Y", "N_Y", "N-Y", "N.Y", "Y N", "Y_N", "Y-N",
        "Y-Q", "Y_Q", "YQ", "Q Y", "Q_Y", "Q-Y", "Y Q",
        "Y-m", "Y_m", "Y.m", "m-Y", "m.Y", "m_Y",
        "N", "Y",
    ]

    /// A date found in a name.
    struct Found {
        var range: Range<String.Index>
        /// The slots it can be (several where day and month could swap).
        var slots: [DateSlot]
        /// For ordering members: year, month, day (1 where not shown).
        var value: (Int, Int, Int)
        var shape: String
    }

    /// The first date in `stem`, in the first shape that matches anywhere.
    static func find(in stem: String) -> Found? {
        for shape in shapes {
            var pattern = ""
            for c in shape {
                switch c {
                case "Y": pattern += #"(\d{4})"#
                case "m", "d": pattern += #"(\d{2})"#
                case "N": pattern += #"(\p{L}+)"#
                case "Q": pattern += #"([Qq])([1-4])"#
                default: pattern += NSRegularExpression.escapedPattern(for: String(c))
                }
            }
            let regex = try! Regex(pattern)
            for match in stem.matches(of: regex) {
                // Not inside a longer number or word.
                let before = match.range.lowerBound > stem.startIndex ? stem[stem.index(before: match.range.lowerBound)] : nil
                let after = match.range.upperBound < stem.endIndex ? stem[match.range.upperBound] : nil
                let firstIsDigit = stem[match.range.lowerBound].isNumber
                let lastIsDigit = stem[stem.index(before: match.range.upperBound)].isNumber
                if let before, before.isNumber && firstIsDigit || before.isLetter && !firstIsDigit { continue }
                if let after, after.isNumber && lastIsDigit || after.isLetter && !lastIsDigit { continue }
                if let found = parse(match, shape: shape, in: stem) { return found }
            }
        }
        return nil
    }

    private static func parse(_ match: Regex<AnyRegexOutput>.Match, shape: String, in stem: String) -> Found? {
        var group = 1
        var numbers: [Character: Int] = [:]
        var name: (month: Int, language: Language, abbreviated: Bool, style: Case)?
        var quarter: (letter: String, value: Int)?
        var parts: [Part] = []
        for c in shape {
            switch c {
            case "Y", "m", "d":
                guard let text = match.output[group].substring, let value = Int(text) else { return nil }
                numbers[c] = value
                parts.append(c == "Y" ? .year : c == "m" ? .month : .day)
                group += 1
            case "N":
                guard let text = match.output[group].substring, let month = month(String(text)) else { return nil }
                let word = String(text)
                let style: Case = word == word.lowercased() ? .lower
                    : word == word.uppercased() && word.count > 1 ? .upper : .capitalized
                name = (month.month, month.language, month.abbreviated, style)
                parts.append(.monthName(month.language, abbreviated: month.abbreviated, style))
                group += 1
            case "Q":
                guard let letter = match.output[group].substring, let text = match.output[group + 1].substring,
                      let value = Int(text) else { return nil }
                quarter = (String(letter), value)
                parts.append(.quarter(letter: String(letter)))
                group += 2
            default:
                if case let .literal(text)? = parts.last {
                    parts[parts.count - 1] = .literal(text + String(c))
                } else {
                    parts.append(.literal(String(c)))
                }
            }
        }
        // With the year last, a first number above 12 is the day.
        if shape.hasSuffix("Y"), let first = numbers["m"], let second = numbers["d"], first > 12, second <= 12,
           shape.firstIndex(of: "m")! < shape.firstIndex(of: "d")! {
            numbers["m"] = second
            numbers["d"] = first
            parts = parts.map { part in
                switch part {
                case .day: .month
                case .month: .day
                default: part
                }
            }
        }
        if let year = numbers["Y"], !(1900...2100).contains(year) { return nil }
        if let month = numbers["m"], !(1...12).contains(month) { return nil }
        if let day = numbers["d"], !(1...31).contains(day) { return nil }
        var slots = [DateSlot(parts)]
        // Two-digit day and month in the same date may be read either way.
        if let day = numbers["d"], let month = numbers["m"], day <= 12, month <= 12 {
            let swapped = parts.map { part -> Part in
                switch part {
                case .day: .month
                case .month: .day
                default: part
                }
            }
            slots.append(DateSlot(swapped))
        }
        let month = numbers["m"] ?? name?.month ?? quarter.map { ($0.value - 1) * 3 + 1 } ?? 1
        let value = (numbers["Y"] ?? 0, month, numbers["d"] ?? 1)
        return Found(range: match.range, slots: slots, value: value, shape: shape)
    }
}

/// Names in a folder that are identical apart from their date: the
/// family's fixed text around a date slot, the same in every member.
public struct NameFamily: Equatable, Sendable {
    public var prefix: String
    public var suffix: String
    public var slot: DateSlot
    public var members: Int
    /// The member with the latest date.
    public var newest: String
    /// The lowercase words of the fixed text, letters only.
    public var words: Set<String>

    /// A name in the family for `date`: the fixed text with the date in
    /// the slot, character for character.
    public func name(for date: Date, calendar: Calendar) -> String {
        prefix + slot.render(date, calendar: calendar) + suffix
    }

    /// The fixed text with the slot shown, such as `{date}_Water_Bill`.
    public var skeleton: String { prefix + "{date}" + suffix }

    /// The families in `stems` (file names without their extension), the
    /// largest first. Two members make a family, and the fixed text must
    /// hold a letter.
    public static func detect(_ stems: [String]) -> [NameFamily] {
        struct Member {
            var stem: String
            var found: DateSlot.Found
            var prefix: String
            var suffix: String
        }
        var groups: [String: [Member]] = [:]
        for stem in Set(stems) {
            guard let found = DateSlot.find(in: stem) else { continue }
            let prefix = String(stem[..<found.range.lowerBound]), suffix = String(stem[found.range.upperBound...])
            guard (prefix + suffix).contains(where: \.isLetter) else { continue }
            // Same fixed text and the same shape of date, month names in the
            // same case; the slot itself is agreed below.
            let style = found.slots[0].parts.compactMap { part -> String? in
                if case let .monthName(_, abbreviated, style) = part { return "\(abbreviated) \(style.rawValue)" }
                if case let .quarter(letter) = part { return letter }
                return nil
            }.joined()
            let key = [prefix, found.shape, style, suffix].joined(separator: "\u{0}")
            groups[key, default: []].append(Member(stem: stem, found: found, prefix: prefix, suffix: suffix))
        }
        var families: [NameFamily] = []
        for members in groups.values where members.count >= 2 {
            // The slot every member allows (day and month told apart by any
            // member where only one reading is a date); German month names
            // where any member's is German only.
            guard var slot = members[0].found.slots.first(where: { slot in
                members.allSatisfy { $0.found.slots.contains(where: { sameNumbers($0, slot) }) }
            }) else { continue }
            if members.contains(where: { member in
                member.found.slots[0].parts.contains { if case .monthName(.german, _, _) = $0 { true } else { false } }
            }) {
                slot.parts = slot.parts.map { part in
                    if case let .monthName(_, abbreviated, style) = part { .monthName(.german, abbreviated: abbreviated, style) } else { part }
                }
            }
            let newest = members.max { ($0.found.value.0, $0.found.value.1, $0.found.value.2, $0.stem)
                < ($1.found.value.0, $1.found.value.1, $1.found.value.2, $1.stem) }!
            let fixed = members[0].prefix + " " + members[0].suffix
            families.append(NameFamily(prefix: members[0].prefix, suffix: members[0].suffix, slot: slot,
                                       members: members.count, newest: newest.stem, words: Set(Self.words(fixed))))
        }
        return families.sorted { ($0.members, $1.skeleton) > ($1.members, $0.skeleton) }
    }

    /// Two slots alike up to which month names they use.
    private static func sameNumbers(_ a: DateSlot, _ b: DateSlot) -> Bool {
        guard a.parts.count == b.parts.count else { return false }
        return zip(a.parts, b.parts).allSatisfy { pair in
            switch pair {
            case (.monthName(_, let x, let s), .monthName(_, let y, let t)): x == y && s == t
            default: pair.0 == pair.1
            }
        }
    }

    /// Lowercase words of letters (two or more), without diacritics.
    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count > 1 }
    }

    /// The words of this family's fixed text that no other family in
    /// `families` has.
    public func ownWords(among families: [NameFamily]) -> Set<String> {
        families.filter { $0 != self }.reduce(words) { $0.subtracting($1.words) }
    }

    /// The families to offer for a document: ranked by how many of their
    /// fixed words occur in `text`, then by size, at most `limit`.
    public static func ranked(_ families: [NameFamily], for text: String, limit: Int = 10) -> [NameFamily] {
        let present = Set(words(text))
        return families.enumerated()
            .map { (family: $0.element, order: $0.offset, score: $0.element.words.intersection(present).count) }
            .sorted { ($0.score, -$0.order) > ($1.score, -$1.order) }
            .prefix(limit).map(\.family)
    }

    /// Whether `text` contradicts choosing this family among `families`:
    /// none of its own words occur in it, while another family's own
    /// words do.
    public func isContradicted(by text: String, among families: [NameFamily]) -> Bool {
        let present = Set(Self.words(text))
        let own = ownWords(among: families)
        guard !own.isEmpty, own.isDisjoint(with: present) else { return false }
        return families.contains { $0 != self && !$0.ownWords(among: families).isDisjoint(with: present) }
    }
}
