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
                Self.monthName(month, language: language, abbreviated: abbreviated, style: style)
            case let .literal(text): text
            }
        }.joined()
    }

    /// The name of `month` (1 to 12) in a language, length, and case.
    static func monthName(_ month: Int, language: Language, abbreviated: Bool, style: Case) -> String {
        let table = switch (language, abbreviated) {
        case (.english, false): english
        case (.english, true): englishShort
        case (.german, false): german
        case (.german, true): germanShort
        }
        let name = table[month - 1]
        return switch style {
        case .capitalized: name
        case .lower: name.lowercased()
        case .upper: name.uppercased()
        }
    }

    /// The case a word is written in.
    static func style(of word: String) -> Case {
        word == word.lowercased() ? .lower : word == word.uppercased() && word.count > 1 ? .upper : .capitalized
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
                let style = style(of: String(text))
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

/// Names in a folder that are identical apart from a few varying parts:
/// a date, a number of three or more digits (an invoice or check number),
/// a month name. Everything else, the fixed text, is the same in every
/// member, and a part with the same value in every member is fixed text.
public struct NameFamily: Equatable, Sendable {
    /// A number that varies between members.
    public struct NumberSlot: Equatable, Sendable {
        /// The digit counts the members show.
        public var lengths: Set<Int>
        /// The digits all members' numbers begin with.
        public var prefix: String
        /// The number in the newest member.
        public var newest: String
        /// Whether members pad the number with zeros to a fixed length.
        public var padded: Bool { lengths.count == 1 && prefix.hasPrefix("0") }
    }

    /// A month name that varies between members, in the newest member's style.
    public struct MonthSlot: Equatable, Sendable {
        public var language: DateSlot.Language
        public var abbreviated: Bool
        public var style: DateSlot.Case
    }

    public enum Piece: Equatable, Sendable {
        case text(String)
        case date(DateSlot)
        case number(NumberSlot)
        case month(MonthSlot)
    }

    public var pieces: [Piece]
    public var members: Int
    /// The member with the latest date (then the highest number).
    public var newest: String
    /// The lowercase words of the fixed text, letters only.
    public var words: Set<String>

    public var number: NumberSlot? {
        pieces.lazy.compactMap { if case let .number(slot) = $0 { slot } else { nil } }.first
    }

    public var month: MonthSlot? {
        pieces.lazy.compactMap { if case let .month(slot) = $0 { slot } else { nil } }.first
    }

    public var hasDate: Bool { pieces.contains { if case .date = $0 { true } else { false } } }

    /// A name in the family: the fixed text, character for character, with
    /// `date` in the date's slot, `number` in the number's (required where
    /// the family has one), and `month` (1 to 12, else the date's month) in
    /// the month's.
    public func name(date: Date, number: String? = nil, month: Int? = nil, calendar: Calendar) -> String? {
        var result = ""
        for piece in pieces {
            switch piece {
            case let .text(text): result += text
            case let .date(slot): result += slot.render(date, calendar: calendar)
            case let .number(slot):
                guard var digits = number, !digits.isEmpty, digits.allSatisfy(\.isASCIIDigit) else { return nil }
                if slot.padded, let length = slot.lengths.first, digits.count < length {
                    digits = String(repeating: "0", count: length - digits.count) + digits
                }
                result += digits
            case let .month(slot):
                let value = month ?? calendar.component(.month, from: date)
                guard (1...12).contains(value) else { return nil }
                result += DateSlot.monthName(value, language: slot.language, abbreviated: slot.abbreviated,
                                             style: slot.style)
            }
        }
        return result
    }

    /// The fixed text with the varying parts shown, such as
    /// `{date}_Check_{number}_Rent_{month}`.
    public var skeleton: String {
        pieces.map { piece in
            switch piece {
            case let .text(text): text
            case .date: "{date}"
            case .number: "{number}"
            case .month: "{month}"
            }
        }.joined()
    }

    /// A stem cut into fixed text and the parts that may vary.
    struct Parsed {
        enum Token {
            case text(String)
            case date(DateSlot.Found, String)
            case number(String)
            case month(Int, DateSlot.Language, abbreviated: Bool, DateSlot.Case, String)

            var raw: String {
                switch self {
                case let .text(text): text
                case let .date(_, text), let .number(text), let .month(_, _, _, _, text): text
                }
            }

            /// Equal for tokens that may stand in the same place of a family.
            var key: String {
                switch self {
                case let .text(text): "t" + text
                case let .date(found, _):
                    "d" + found.shape + found.slots[0].parts.compactMap { part -> String? in
                        if case let .monthName(_, abbreviated, style) = part { return "\(abbreviated)\(style.rawValue)" }
                        if case let .quarter(letter) = part { return letter }
                        return nil
                    }.joined()
                case .number: "n"
                case .month: "m"
                }
            }
        }

        var stem: String
        var tokens: [Token]

        init(_ stem: String) {
            self.stem = stem
            var tokens: [Token] = []
            func split(_ text: Substring) {
                var run = ""
                func flush() {
                    guard !run.isEmpty else { return }
                    if run.allSatisfy(\.isASCIIDigit), run.count >= 3 {
                        tokens.append(.number(run))
                    } else if run.allSatisfy(\.isLetter), run.count >= 3, let month = DateSlot.month(run) {
                        tokens.append(.month(month.month, month.language, abbreviated: month.abbreviated,
                                             DateSlot.style(of: run), run))
                    } else {
                        tokens.append(.text(run))
                    }
                    run = ""
                }
                for c in text {
                    if c.isLetter || c.isNumber {
                        run.append(c)
                    } else {
                        flush()
                        tokens.append(.text(String(c)))
                    }
                }
                flush()
            }
            if let found = DateSlot.find(in: stem) {
                split(stem[..<found.range.lowerBound])
                tokens.append(.date(found, String(stem[found.range])))
                split(stem[found.range.upperBound...])
            } else {
                split(stem[...])
            }
            self.tokens = tokens
        }
    }

    /// The families in `stems` (file names without their extension), the
    /// largest first. Two members make a family; its fixed text must hold
    /// a letter, and at most one date, one number, and one month may vary.
    public static func detect(_ stems: [String]) -> [NameFamily] {
        var groups: [[String]: [Parsed]] = [:]
        for stem in Set(stems) {
            let parsed = Parsed(stem)
            guard parsed.tokens.contains(where: { if case .text = $0 { false } else { true } }) else { continue }
            groups[parsed.tokens.map(\.key), default: []].append(parsed)
        }
        var families: [NameFamily] = []
        for members in groups.values where members.count >= 2 {
            if let family = family(of: members) { families.append(family) }
        }
        return families.sorted { ($0.members, $1.skeleton) > ($1.members, $0.skeleton) }
    }

    private static func family(of members: [Parsed]) -> NameFamily? {
        // Order members by date, then by number, to find the newest.
        func order(_ member: Parsed) -> (Int, Int, Int, String, String) {
            var date = (0, 0, 0), number = ""
            for token in member.tokens {
                if case let .date(found, _) = token { date = found.value }
                if case let .number(digits) = token, number.isEmpty { number = digits }
            }
            return (date.0, date.1, date.2, String(repeating: "0", count: max(0, 20 - number.count)) + number, member.stem)
        }
        let newest = members.max { order($0) < order($1) }!
        var pieces: [Piece] = []
        var varying: [String: Int] = [:]
        for (index, token) in newest.tokens.enumerated() {
            let values = members.map { $0.tokens[index].raw }
            if Set(values).count == 1 {
                pieces.append(.text(token.raw))
                continue
            }
            switch token {
            case .text:
                return nil
            case .date:
                // The slot every member allows (day and month told apart by
                // any member where only one reading is a date); German month
                // names where any member's is German only.
                let founds = members.compactMap { if case let .date(found, _) = $0.tokens[index] { found } else { nil } }
                guard var slot = founds[0].slots.first(where: { slot in
                    founds.allSatisfy { $0.slots.contains(where: { sameNumbers($0, slot) }) }
                }) else { return nil }
                if founds.contains(where: { found in
                    found.slots[0].parts.contains { if case .monthName(.german, _, _) = $0 { true } else { false } }
                }) {
                    slot.parts = slot.parts.map { part in
                        if case let .monthName(_, abbreviated, style) = part {
                            .monthName(.german, abbreviated: abbreviated, style)
                        } else { part }
                    }
                }
                pieces.append(.date(slot))
                varying["date", default: 0] += 1
            case let .number(digits):
                var prefix = values[0]
                for value in values.dropFirst() {
                    prefix = String(zip(prefix, value).prefix { $0 == $1 }.map(\.0))
                }
                pieces.append(.number(NumberSlot(lengths: Set(values.map(\.count)), prefix: prefix, newest: digits)))
                varying["number", default: 0] += 1
            case let .month(_, language, abbreviated, style, _):
                let german = members.contains { member in
                    if case let .month(_, .german, _, _, raw) = member.tokens[index] {
                        DateSlot.month(raw)?.language == .german
                    } else { false }
                }
                pieces.append(.month(MonthSlot(language: german ? .german : language, abbreviated: abbreviated,
                                               style: style)))
                varying["month", default: 0] += 1
            }
        }
        guard varying.values.allSatisfy({ $0 <= 1 }) else { return nil }
        // Merge neighboring fixed text.
        var merged: [Piece] = []
        for piece in pieces {
            if case let .text(text) = piece, case let .text(previous)? = merged.last {
                merged[merged.count - 1] = .text(previous + text)
            } else {
                merged.append(piece)
            }
        }
        let fixed = merged.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: " ")
        guard fixed.contains(where: \.isLetter) else { return nil }
        return NameFamily(pieces: merged, members: members.count, newest: newest.stem, words: Set(words(fixed)))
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

    /// A number in a document that may fill a family's number slot.
    public struct NumberCandidate: Equatable, Sendable {
        /// The digits as they would stand in the name.
        public var digits: String
        /// The text line it was found on.
        public var line: String
        /// Whether it begins with the digits all members' numbers begin with.
        public var sharesPrefix: Bool
    }

    /// The numbers in `text` that may fill this family's number slot: runs
    /// of digits of a length the members show (or shorter, where members pad
    /// with zeros), those that share the most leading digits with the newest
    /// member's number first.
    public func numberCandidates(in text: String) -> [NumberCandidate] {
        guard let slot = number else { return [] }
        var found: [(candidate: NumberCandidate, shared: Int, order: Int)] = []
        var seen: Set<String> = []
        for line in text.split(whereSeparator: \.isNewline) {
            for match in line.matches(of: /\d+/) {
                let start = match.range.lowerBound, end = match.range.upperBound
                if start > line.startIndex, line[line.index(before: start)].isNumber { continue }
                if end < line.endIndex, line[end].isNumber { continue }
                var digits = String(match.output)
                // Padded only where the run is as long as the members' numbers
                // without their leading zeros.
                let zeros = slot.prefix.prefix { $0 == "0" }.count
                if slot.padded, let length = slot.lengths.first, digits.count < length, digits.count >= length - zeros {
                    digits = String(repeating: "0", count: length - digits.count) + digits
                }
                guard slot.lengths.contains(digits.count) else { continue }
                // A year is not taken for a number, unless it begins like the members'.
                if digits.count == 4, let year = Int(digits), (1900...2100).contains(year),
                   slot.prefix.isEmpty || !digits.hasPrefix(slot.prefix) { continue }
                guard seen.insert(digits).inserted else { continue }
                let shared = zip(digits, slot.newest).prefix { $0 == $1 }.count
                let candidate = NumberCandidate(digits: digits, line: String(line).trimmingCharacters(in: .whitespaces),
                                                sharesPrefix: !slot.prefix.isEmpty && digits.hasPrefix(slot.prefix))
                found.append((candidate, shared, found.count))
            }
        }
        return found.sorted { ($0.shared, -$0.order) > ($1.shared, -$1.order) }.map(\.candidate)
    }

    /// The number the code takes without asking: the only candidate that
    /// shares the members' leading digits, where they share two or more.
    public func evidentNumber(in candidates: [NumberCandidate]) -> String? {
        guard let slot = number, slot.prefix.count >= 2 else { return nil }
        let sharing = candidates.filter(\.sharesPrefix)
        return sharing.count == 1 ? sharing[0].digits : nil
    }

    /// The months named in `text` (capitalized words, full or abbreviated,
    /// in English or German), in order of first appearance.
    public static func months(in text: String) -> [Int] {
        var result: [Int] = []
        for word in text.split(whereSeparator: { !$0.isLetter }) where word.count >= 3 && word.first!.isUppercase {
            if let month = DateSlot.month(String(word))?.month, !result.contains(month) { result.append(month) }
        }
        return result
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
