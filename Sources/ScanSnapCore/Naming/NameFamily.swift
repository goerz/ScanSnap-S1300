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

    /// The shapes a name's first date takes, the more specific first; a
    /// year, month, or quarter standing alone is a part of its own. Y is a
    /// year, m a month, d a day (two digits each but the year), N a month
    /// name, Q a quarter (Q1 to Q4); other characters stand for themselves.
    static let shapes = [
        // Where the year comes last, day and month may come in either order.
        "Y-m-d", "Y_m_d", "Y.m.d", "Ymd", "d.m.Y", "m-d-Y", "m_d_Y",
        "N Y", "N_Y", "N-Y", "N.Y", "Y N", "Y_N", "Y-N",
        "Y-Q", "Y_Q", "YQ", "Q Y", "Q_Y", "Q-Y", "Y Q",
        "Y-m", "Y_m", "Y.m", "m-Y", "m.Y", "m_Y",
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

/// A file name with the date of the folder it lies in, where that folder
/// or one above it is named by a date alone (a tax year's folder, say).
public struct FolderName: Equatable, Sendable {
    public var stem: String
    public var folderYear: Int?

    public init(_ stem: String, folderYear: Int? = nil) {
        self.stem = stem
        self.folderYear = folderYear
    }
}

/// Names that are equal apart from parts that vary by nature: a first
/// date in any known shape, a year, a quarter, a month name, a number of
/// three or more digits. A part with the same value in every member is
/// fixed text. A part after the first date is filled by a rule that holds
/// in every member where there is one, else from the document's text.
public struct NameFamily: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable { case year, quarter, month, number }

    /// How a part follows from what is known of a new document.
    public enum Rule: Equatable, Sendable {
        /// The folder's year plus an offset (a tax year's folder).
        case folderYear(offset: Int)
        /// The first date's year plus an offset.
        case dateYear(offset: Int)
        /// The first date's month.
        case dateMonth
        /// A value for each month of the first date, as the members show it:
        /// a quarter or month, or for a year the offset from the date's year.
        case byMonth([Int: Int])
    }

    public struct Part: Equatable, Sendable {
        public var kind: Kind
        public var rule: Rule?
        /// How many members show the rule.
        public var agreeing: Int = 0
        /// Year and number: the digit counts members show. Number: the
        /// digits all begin with, and the newest member's.
        public var lengths: Set<Int> = []
        public var prefix: String = ""
        /// The prefix's leading zeros and its first significant digit.
        public var seriesLead: Substring {
            prefix.prefix(min(prefix.prefix { $0 == "0" }.count + 1, prefix.count))
        }
        public var newest: String = ""
        /// Month: its style; quarter: the letter as written.
        public var language: DateSlot.Language = .english
        public var abbreviated = false
        public var style: DateSlot.Case = .capitalized
        public var letter = "Q"

        /// Whether members pad the number with zeros to a fixed length.
        public var padded: Bool { kind == .number && lengths.count == 1 && prefix.hasPrefix("0") }

        func render(_ value: Int) -> String {
            switch kind {
            case .year: String(format: "%04d", value)
            case .quarter: letter + String(value)
            case .month: DateSlot.monthName(value, language: language, abbreviated: abbreviated, style: style)
            case .number: String(value)
            }
        }
    }

    public enum Piece: Equatable, Sendable {
        case text(String)
        /// The first date.
        case date(DateSlot)
        case part(Part)
    }

    public var pieces: [Piece]
    public var members: Int
    /// The member with the latest date (then folder, then number).
    public var newest: String
    /// The lowercase words of the fixed text, letters only.
    public var words: Set<String>

    public init(pieces: [Piece], members: Int, newest: String, words: Set<String>) {
        self.pieces = pieces
        self.members = members
        self.newest = newest
        self.words = words
    }

    public var parts: [Part] { pieces.compactMap { if case let .part(part) = $0 { part } else { nil } } }
    public var hasDate: Bool { pieces.contains { if case .date = $0 { true } else { false } } }
    public func part(_ kind: Kind) -> Part? { parts.first { $0.kind == kind } }

    /// What a new member is made of: its first date, its folder's year,
    /// and values picked from its text for the parts without a rule.
    public struct Fill: Equatable, Sendable {
        public var date: Date
        public var folderYear: Int?
        public var picked: [Kind: String]

        public init(date: Date, folderYear: Int? = nil, picked: [Kind: String] = [:]) {
            self.date = date
            self.folderYear = folderYear
            self.picked = picked
        }
    }

    /// The value a part's rule gives, nil where it gives none (no folder
    /// year, or a month the members do not show).
    func ruled(_ part: Part, _ fill: Fill, calendar: Calendar) -> Int? {
        let year = calendar.component(.year, from: fill.date), month = calendar.component(.month, from: fill.date)
        switch part.rule {
        case let .folderYear(offset)?: return fill.folderYear.map { $0 + offset }
        case let .dateYear(offset)?: return hasDate ? year + offset : nil
        case .dateMonth?: return hasDate ? month : nil
        case let .byMonth(table)?:
            guard hasDate, let value = table[month] else { return nil }
            return part.kind == .year ? year + value : value
        case nil: return nil
        }
    }

    /// The kinds of part a new member's text must supply: those without a
    /// rule that gives a value for `fill`.
    public func open(_ fill: Fill, calendar: Calendar) -> [Kind] {
        parts.filter { ruled($0, fill, calendar: calendar) == nil }.map(\.kind)
    }

    /// A name in the family, the fixed text character for character; nil
    /// where a part cannot be filled.
    public func name(_ fill: Fill, calendar: Calendar) -> String? {
        var result = ""
        for piece in pieces {
            switch piece {
            case let .text(text): result += text
            case let .date(slot): result += slot.render(fill.date, calendar: calendar)
            case let .part(part):
                if let value = ruled(part, fill, calendar: calendar) {
                    result += part.render(value)
                } else if let picked = fill.picked[part.kind], let value = Self.value(of: picked, as: part) {
                    result += value
                } else {
                    return nil
                }
            }
        }
        return result
    }

    /// A picked value as the part shows it.
    static func value(of picked: String, as part: Part) -> String? {
        switch part.kind {
        case .number:
            var digits = picked.filter(\.isASCIIDigit)
            if part.padded, let length = part.lengths.first, digits.count < length {
                digits = String(repeating: "0", count: length - digits.count) + digits
            }
            return digits.isEmpty || !part.lengths.contains(digits.count) ? nil : digits
        case .year:
            guard let year = Int(picked), (1900...2100).contains(year) else { return nil }
            return part.render(year)
        case .quarter:
            guard let digit = picked.last(where: \.isNumber), let quarter = Int(String(digit)), (1...4).contains(quarter)
            else { return nil }
            return part.render(quarter)
        case .month:
            guard let month = DateSlot.month(picked)?.month ?? Int(picked), (1...12).contains(month) else { return nil }
            return part.render(month)
        }
    }

    /// What a name shows of this family's parts, where it is a member: its
    /// first date (year, month, day) and the value of each part.
    public struct Match: Equatable, Sendable {
        public var date: (Int, Int, Int)?
        public var values: [Kind: Int]
        public var raw: [Kind: String]

        public static func == (a: Match, b: Match) -> Bool {
            a.date.map { [$0.0, $0.1, $0.2] } == b.date.map { [$0.0, $0.1, $0.2] } && a.values == b.values && a.raw == b.raw
        }
    }

    /// The parts of `stem`, if it has this family's form: the fixed text
    /// alike, a date in the slot's form, and parts of the kinds in place.
    public func matches(_ stem: String) -> Match? {
        let parsed = Parsed(FolderName(stem))
        guard parsed.tokens.count == pieces.count else { return nil }
        var match = Match(date: nil, values: [:], raw: [:])
        for (piece, token) in zip(pieces, parsed.tokens) {
            switch (piece, token) {
            case let (.text(text), _):
                guard token.raw == text else { return nil }
            case let (.date(slot), .date(found, _)):
                guard found.slots.contains(where: { Self.sameNumbers($0, slot) }) else { return nil }
                match.date = found.value
            case let (.part(part), .part(kind, value, raw)):
                guard part.kind == kind else { return nil }
                match.values[kind] = value
                match.raw[kind] = raw
            default:
                return nil
            }
        }
        return match
    }

    /// The fixed text with the varying parts shown, such as
    /// `{date}_Check_{number}_Rent_{month}`.
    public var skeleton: String {
        pieces.map { piece in
            switch piece {
            case let .text(text): text
            case .date: "{date}"
            case let .part(part): "{\(part.kind.rawValue)}"
            }
        }.joined()
    }

    /// Where each part comes from, for `-v`.
    public var sources: [String] {
        parts.map { part in
            let source = switch part.rule {
            case .folderYear(0)?: "the folder's year"
            case let .folderYear(offset)?: "the folder's year \(offset > 0 ? "+" : "")\(offset)"
            case .dateYear(0)?: "the date's year"
            case let .dateYear(offset)?: "the date's year \(offset > 0 ? "+" : "")\(offset)"
            case .dateMonth?: "the date's month"
            case .byMonth?: "the date's month, by the members' table"
            case nil: "the document"
            }
            return part.rule == nil ? "\(part.kind.rawValue) from the document"
                : "\(part.kind.rawValue) from \(source), as in \(part.agreeing == members ? "all \(members)" : "\(part.agreeing) of \(members)") names"
        }
    }

    /// A stem cut into fixed text and the parts that may vary.
    struct Parsed {
        enum Token {
            case text(String)
            case date(DateSlot.Found, String)
            case part(Kind, Int, String)

            var raw: String {
                switch self {
                case let .text(text), let .date(_, text), let .part(_, _, text): text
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
                case let .part(kind, _, raw):
                    switch kind {
                    case .month:
                        "m\(DateSlot.month(raw)!.abbreviated)\(DateSlot.style(of: raw).rawValue)"
                    case .quarter: "q" + raw.prefix(1)
                    default: kind.rawValue
                    }
                }
            }
        }

        var name: FolderName
        var tokens: [Token]

        init(_ name: FolderName) {
            self.name = name
            var tokens: [Token] = []
            func split(_ text: Substring) {
                var run = ""
                func flush() {
                    guard !run.isEmpty else { return }
                    if run.allSatisfy(\.isASCIIDigit), run.count == 4, let year = Int(run), (1900...2100).contains(year) {
                        tokens.append(.part(.year, year, run))
                    } else if run.allSatisfy(\.isASCIIDigit), run.count >= 3 {
                        tokens.append(.part(.number, 0, run))
                    } else if run.count == 2, "Qq".contains(run.first!), let q = Int(String(run.last!)), (1...4).contains(q) {
                        tokens.append(.part(.quarter, q, run))
                    } else if run.allSatisfy(\.isLetter), run.count >= 3, let month = DateSlot.month(run) {
                        tokens.append(.part(.month, month.month, run))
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
            if let found = DateSlot.find(in: name.stem) {
                split(name.stem[..<found.range.lowerBound])
                tokens.append(.date(found, String(name.stem[found.range])))
                split(name.stem[found.range.upperBound...])
            } else {
                split(name.stem[...])
            }
            self.tokens = tokens
        }

        var date: DateSlot.Found? {
            tokens.lazy.compactMap { if case let .date(found, _) = $0 { found } else { nil } }.first
        }
    }

    /// The families in `names`, the largest first. Two members make a
    /// family; its fixed text must hold a letter, and at most one part of
    /// each kind may vary.
    /// A family applies only where the destination holds little else: at
    /// least this many members ...
    public static let dominantMembers = 3
    /// ... that are at least this share of the names read for it.
    public static let dominantShare = 0.8

    /// The family that names new documents for a destination whose names
    /// (`names` of them, its own and its dated neighbors') form `families`:
    /// the one with at least `dominantMembers` members that are at least
    /// `dominantShare` of the names, or nil. The document's text plays no
    /// part. Measured on the user's files, the earlier design (the model
    /// chose among the families, a check of the text's own words set wrong
    /// choices aside) applied the wrong series to a third of the scans,
    /// one-off documents included; this rule gave one wrong name in 1,256.
    public static func dominant(_ families: [NameFamily], names: Int) -> NameFamily? {
        guard names > 0 else { return nil }
        return families.filter { $0.members >= dominantMembers && Double($0.members) >= dominantShare * Double(names) }
            .max { $0.members < $1.members }
    }

    public static func detect(_ names: [FolderName]) -> [NameFamily] {
        var groups: [[String]: [Parsed]] = [:]
        var seen: Set<String> = []
        for name in names where seen.insert(name.stem).inserted {
            let parsed = Parsed(name)
            guard parsed.tokens.contains(where: { if case .text = $0 { false } else { true } }) else { continue }
            groups[parsed.tokens.map(\.key), default: []].append(parsed)
        }
        var families: [NameFamily] = []
        for members in groups.values where members.count >= 2 {
            if let family = family(of: members) { families.append(family) }
        }
        return families.sorted { ($0.members, $1.skeleton) > ($1.members, $0.skeleton) }
    }

    public static func detect(_ stems: [String]) -> [NameFamily] { detect(stems.map { FolderName($0) }) }

    private static func family(of members: [Parsed]) -> NameFamily? {
        func order(_ member: Parsed) -> (Int, Int, Int, Int, String, String) {
            let date = member.date?.value ?? (0, 0, 0)
            var number = ""
            for case let .part(.number, _, digits) in member.tokens where number.isEmpty { number = digits }
            return (date.0, date.1, date.2, member.name.folderYear ?? 0,
                    String(repeating: "0", count: max(0, 20 - number.count)) + number, member.name.stem)
        }
        let newest = members.max { order($0) < order($1) }!
        var pieces: [Piece] = []
        var kinds: Set<Kind> = []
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
                let founds = members.compactMap(\.date)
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
            case let .part(kind, _, raw):
                guard kinds.insert(kind).inserted else { return nil }
                var part = Part(kind: kind)
                let observed = members.map { member -> (value: Int, raw: String, member: Parsed) in
                    guard case let .part(_, value, raw) = member.tokens[index] else { fatalError("tokens differ") }
                    return (value, raw, member)
                }
                switch kind {
                case .number:
                    part.lengths = Set(values.map(\.count))
                    part.prefix = values.dropFirst().reduce(values[0]) { prefix, value in
                        String(zip(prefix, value).prefix { $0 == $1 }.map(\.0))
                    }
                    part.newest = raw
                case .year:
                    part.lengths = [4]
                case .quarter:
                    part.letter = String(raw.prefix(1))
                case .month:
                    let month = DateSlot.month(raw)!
                    part.abbreviated = month.abbreviated
                    part.style = DateSlot.style(of: raw)
                    // German where any member's month is German only (English wins
                    // where both languages write a month alike).
                    part.language = observed.contains { DateSlot.month($0.raw)?.language == .german } ? .german : month.language
                }
                (part.rule, part.agreeing) = rule(for: kind, observed.map { ($0.value, $0.member) })
                pieces.append(.part(part))
            }
        }
        // At least one part varies, and the fixed text holds a letter.
        guard pieces.contains(where: { if case .text = $0 { false } else { true } }) else { return nil }
        let fixed = pieces.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
        guard fixed.contains(where: \.isLetter) else { return nil }
        return NameFamily(pieces: pieces, members: members.count, newest: newest.name.stem, words: Set(words(fixed)))
    }

    /// The first rule that at least two members show and none contradicts:
    /// the folder's year, the date's year (each with a constant offset),
    /// the date's month, then a table by the date's month.
    private static func rule(for kind: Kind, _ observed: [(value: Int, member: Parsed)]) -> (Rule?, Int) {
        guard kind != .number else { return (nil, 0) }
        func agreed(_ offsets: [Int?]) -> (offset: Int, count: Int)? {
            let known = offsets.compactMap { $0 }
            guard known.count >= 2, Set(known).count == 1 else { return nil }
            return (known[0], known.count)
        }
        let dates = observed.map(\.member.date)
        if kind == .year {
            if let found = agreed(observed.map { o in o.member.name.folderYear.map { o.value - $0 } }) {
                return (.folderYear(offset: found.offset), found.count)
            }
            if let found = agreed(zip(observed, dates).map { o, d in d.map { o.value - $0.value.0 } }) {
                return (.dateYear(offset: found.offset), found.count)
            }
        }
        if kind == .month, let found = agreed(zip(observed, dates).map { o, d in d.map { o.value == $0.value.1 ? 0 : 1 } }),
           found.offset == 0 {
            return (.dateMonth, found.count)
        }
        // A table by month: only from dates that show their month.
        var table: [Int: Int] = [:]
        var count = 0
        for (o, d) in zip(observed, dates) {
            guard let d, d.shape.contains("m") || d.shape.contains("N") else { continue }
            let month = d.value.1
            let value = kind == .year ? o.value - d.value.0 : o.value
            // A year a month's table gives is the date's year, or one next to it.
            if kind == .year, abs(value) > 1 { return (nil, 0) }
            if let known = table[month], known != value { return (nil, 0) }
            table[month] = value
            count += 1
        }
        // The table must be told by more than one member per entry on
        // average, so that a part that varies freely is not taken for one.
        guard count >= 2, count > table.count else { return (nil, 0) }
        return (.byMonth(table), count)
    }

    /// Two slots alike up to which month names they use.
    static func sameNumbers(_ a: DateSlot, _ b: DateSlot) -> Bool {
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

    /// Whether `text` supports choosing this family: at least one of its
    /// own words (among `families`) occurs in it, and every other family
    /// of `offered` has fewer of its own words in it. A wrong family is worse
    /// than none, and the model's choice alone picks the wrong one of
    /// similar families too often.
    public func isSupported(by text: String, among families: [NameFamily], offered: [NameFamily]) -> Bool {
        let present = Set(Self.words(text))
        func hits(_ family: NameFamily) -> Int { family.ownWords(among: families).intersection(present).count }
        let own = hits(self)
        return own > 0 && offered.allSatisfy { $0 == self || hits($0) < own }
    }

    /// A value in a document's text that may fill a part.
    public struct Candidate: Equatable, Sendable {
        public var kind: Kind
        /// As it would stand in the name for a number; the year, the
        /// quarter's digit, or the month's number otherwise.
        public var value: String
        /// The text line it was found on.
        public var line: String
        /// A number: whether it begins with the digits all members' do.
        public var sharesPrefix = false
    }

    /// What `text` holds of a part's kind, in order of appearance (numbers:
    /// those sharing the most leading digits with the newest member's
    /// first). Numbers have a length the members show, or are shorter
    /// where members pad with zeros; a year is not taken for a number
    /// unless it begins like the members', and where they share
    /// `seriesPrefix` or more digits, a number must begin with their
    /// leading zeros and first significant digit.
    public static let seriesPrefix = 3

    public static func candidates(for part: Part, in text: String) -> [Candidate] {
        var found: [(candidate: Candidate, rank: Int, order: Int)] = []
        func add(_ value: String, _ line: Substring, rank: Int = 0, sharesPrefix: Bool = false) {
            guard !found.contains(where: { $0.candidate.value == value }) else { return }
            found.append((Candidate(kind: part.kind, value: value, line: line.trimmingCharacters(in: .whitespaces),
                                    sharesPrefix: sharesPrefix), rank, found.count))
        }
        for line in text.split(whereSeparator: \.isNewline) {
            switch part.kind {
            case .number, .year:
                for match in line.matches(of: /\d+/) {
                    let start = match.range.lowerBound, end = match.range.upperBound
                    if start > line.startIndex, line[line.index(before: start)].isNumber { continue }
                    if end < line.endIndex, line[end].isNumber { continue }
                    var digits = String(match.output)
                    let isYear = digits.count == 4 && Int(digits).map { (1900...2100).contains($0) } == true
                    if part.kind == .year {
                        if isYear { add(digits, line) }
                        continue
                    }
                    let zeros = part.prefix.prefix { $0 == "0" }.count
                    if part.padded, let length = part.lengths.first, digits.count < length, digits.count >= length - zeros {
                        digits = String(repeating: "0", count: length - digits.count) + digits
                    }
                    guard part.lengths.contains(digits.count) else { continue }
                    if isYear, part.prefix.isEmpty || !digits.hasPrefix(part.prefix) { continue }
                    // Members that share `seriesPrefix` or more leading
                    // digits are a series (invoice or account numbers): a
                    // number with other leading zeros or another first
                    // significant digit is not one of them. The rest of
                    // the shared digits may change as the series grows.
                    if part.prefix.count >= Self.seriesPrefix, !digits.hasPrefix(part.seriesLead) { continue }
                    add(digits, line, rank: zip(digits, part.newest).prefix { $0 == $1 }.count,
                        sharesPrefix: !part.prefix.isEmpty && digits.hasPrefix(part.prefix))
                }
            case .quarter:
                for match in line.matches(of: /(?i)\bQ\s?([1-4])\b|\b([1-4])(?:st|nd|rd|th)?\.?\s+(?:quarter|quartal)\b|\b(?:quarter|quartal)\s+([1-4])\b/) {
                    if let digit = match.1 ?? match.2 ?? match.3 { add(String(digit), line) }
                }
            case .month:
                for word in line.split(whereSeparator: { !$0.isLetter }) where word.count >= 3 && word.first!.isUppercase {
                    if let month = DateSlot.month(String(word))?.month { add(String(month), line) }
                }
            }
        }
        return found.sorted { ($0.rank, -$0.order) > ($1.rank, -$1.order) }.map(\.candidate)
    }

    /// The number the code takes without asking: the only candidate that
    /// shares the members' leading digits, where they share two or more.
    public func evidentNumber(in candidates: [Candidate]) -> String? {
        guard let part = part(.number), part.prefix.count >= 2 else { return nil }
        let sharing = candidates.filter { $0.kind == .number && $0.sharesPrefix }
        return sharing.count == 1 ? sharing[0].value : nil
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
