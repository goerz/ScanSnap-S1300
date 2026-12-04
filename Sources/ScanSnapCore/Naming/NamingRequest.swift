// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The text a name is proposed from: the first page that is not blank,
/// cut at a line, and following pages while the text is shorter than a
/// cover sheet's.
public struct NamingText: Equatable, Sendable {
    public var text: String
    /// The pages it comes from, counted from 1.
    public var pages: [Int]
    /// Whether later pages cannot change it: it is long enough, has its
    /// most pages, or stopped at a page that has text. False while it ends
    /// at a page still being read or at the last page so far.
    public var complete: Bool

    public init(text: String, pages: [Int], complete: Bool = true) {
        self.text = text
        self.pages = pages
        self.complete = complete
    }

    /// The text grows by following pages while under this many characters.
    public static let coverSheet = 300
    public static let maxPages = 3

    /// `pages` in document order; nil text for a page not recognized yet,
    /// which ends the selection (the proposal waits for it).
    public static func select(_ pages: [(text: PageText?, blank: Bool)], maxCharacters: Int) -> NamingText? {
        var lines: [String] = []
        var used: [Int] = []
        var length = 0
        var complete = false
        for (index, page) in pages.enumerated() {
            if page.blank { continue }
            guard let text = page.text else { break }
            let pageLines = text.lines.map(\.text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if pageLines.isEmpty { continue }
            if !used.isEmpty, length >= coverSheet {
                complete = true
                break
            }
            used.append(index + 1)
            for line in pageLines {
                if length + line.count + 1 > maxCharacters {
                    return NamingText(text: lines.joined(separator: "\n"), pages: used, complete: true)
                }
                lines.append(line)
                length += line.count + 1
            }
            if length >= coverSheet || used.count == maxPages {
                complete = true
                break
            }
        }
        return used.isEmpty ? nil : NamingText(text: lines.joined(separator: "\n"), pages: used, complete: complete)
    }

    /// The text cut at the last line that ends within `characters`.
    public func cut(to characters: Int) -> NamingText {
        guard text.count > characters else { return self }
        var kept: [Substring] = []
        var length = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if length + line.count + 1 > characters { break }
            kept.append(line)
            length += line.count + 1
        }
        return NamingText(text: kept.joined(separator: "\n"), pages: pages, complete: complete)
    }
}

/// A date found in a document's text.
public struct DateCandidate: Equatable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int
    /// The page, counted from 1.
    public var page: Int
    /// Whether it stands in the top third of the page, where letter dates are.
    public var top: Bool

    public var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }

    public func date(calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    }

    /// The full dates in `pages` (a page number with its text), in reading
    /// order, each once, at most `limit`: numeric dates (ISO, day first with
    /// dots, month first with slashes) and dates with a month name in
    /// English or German. A date needs its year, so that weekdays and times
    /// are not taken for dates. (NSDataDetector is not used: it misses dates
    /// after a word and reads some as today's.)
    public static func find(_ pages: [(number: Int, text: PageText)], limit: Int = 12,
                            calendar: Calendar = .current) -> [DateCandidate] {
        var result: [DateCandidate] = []
        func add(_ y: Int, _ m: Int, _ d: Int, page: Int, top: Bool) {
            guard (1900...2100).contains(y), (1...12).contains(m), (1...31).contains(d),
                  calendar.date(from: DateComponents(year: y, month: m, day: d)).map({ calendar.component(.day, from: $0) == d }) == true,
                  !result.contains(where: { $0.year == y && $0.month == m && $0.day == d }) else { return }
            result.append(DateCandidate(year: y, month: m, day: d, page: page, top: top))
        }
        for (number, page) in pages {
            for line in page.lines {
                let text = line.text
                let top = line.box.center.y < Double(page.height) / 3
                var found: [(range: Range<String.Index>, y: Int, m: Int, d: Int)] = []
                // Swift's Regex has no lookbehind: a match right after a digit is skipped here.
                func free(_ range: Range<String.Index>) -> Bool {
                    range.lowerBound == text.startIndex || !text[text.index(before: range.lowerBound)].isNumber
                }
                for match in text.matches(of: /(\d{4})-(\d{2})-(\d{2})(?!\d)/) where free(match.range) {
                    found.append((match.range, Int(match.1)!, Int(match.2)!, Int(match.3)!))
                }
                for match in text.matches(of: /(\d{1,2})\.\s?(\d{1,2})\.\s?(\d{4})(?!\d)/) where free(match.range) {
                    found.append((match.range, Int(match.3)!, Int(match.2)!, Int(match.1)!))
                }
                // "3. Dezember 2026", "3 December 2026", "December 3, 2026", "December 3,2026", "Dec. 3 2026".
                for match in text.matches(of: /(\d{1,2})\.?\s+(\p{L}{3,})\.?(?:,\s*|\s+)(\d{4})(?!\d)/) where free(match.range) {
                    if let month = DateSlot.month(String(match.2))?.month {
                        found.append((match.range, Int(match.3)!, month, Int(match.1)!))
                    }
                }
                for match in text.matches(of: /(\p{L}{3,})\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,\s*|\s+)(\d{4})(?!\d)/) {
                    if let month = DateSlot.month(String(match.1))?.month {
                        found.append((match.range, Int(match.3)!, month, Int(match.2)!))
                    }
                }
                // US slashes, month first unless the first number cannot be a month.
                for match in text.matches(of: /(\d{1,2})\/(\d{1,2})\/(\d{4}|\d{2})(?!\d)/) where free(match.range) {
                    var (m, d) = (Int(match.1)!, Int(match.2)!)
                    if m > 12 { (m, d) = (d, m) }
                    let y = Int(match.3)!
                    found.append((match.range, match.3.count == 2 ? 2000 + y : y, m, d))
                }
                for date in found.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                    add(date.y, date.m, date.d, page: number, top: top)
                }
            }
        }
        return Array(result.prefix(limit))
    }
}

/// The answer of the extractor, as it came: every value is checked by
/// `NamingRequest.resolve` before it is used.
public struct NameAnswer: Equatable, Sendable {
    public var values: [String: String]

    public init(_ values: [String: String] = [:]) { self.values = values }

    public subscript(key: String) -> String? {
        get { values[key] }
        set { values[key] = newValue }
    }

    static let keys = ["title", "sender", "kind", "date", "family"] + NameFamily.Kind.allCases.map(\.rawValue)

    /// Reads a plain answer in the line format `key: value`. Text around the
    /// lines, the case of the keys, list markers, bold markup, and quotes
    /// around values are tolerated; a missing line leaves its field empty.
    /// The first line for a key counts.
    public static func parsePlain(_ text: String) -> NameAnswer {
        var values: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            line = line.trimmingPrefix(/[-*•>]+\s*/).trimmingCharacters(in: .whitespaces)
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard keys.contains(key), values[key] == nil else { continue }
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            for (open, close) in [("\"", "\""), ("'", "'"), ("“", "”"), ("`", "`"), ("‘", "’"), ("«", "»")]
            where value.count >= 2 && value.hasPrefix(open) && value.hasSuffix(close) {
                value = String(value.dropFirst(open.count).dropLast(close.count))
            }
            values[key] = value.trimmingCharacters(in: .whitespaces)
        }
        return NameAnswer(values)
    }

    /// Whether every key asked for has a line.
    public func isComplete(asking keys: [String]) -> Bool { keys.allSatisfy { values[$0] != nil } }
}

/// What the extractor is asked, and how its answer is checked: the closed
/// lists of dates, families, and family parts it chooses from.
public struct NamingRequest: Sendable {
    public var text: NamingText
    public var dates: [DateCandidate]
    /// The families offered, best first.
    public var families: [NameFamily]
    /// All families of the folder, for the guard against contradictions.
    public var allFamilies: [NameFamily]
    /// The values offered for the parts of offered families that may need
    /// the document: per kind, those of every such family.
    public var candidates: [NameFamily.Kind: [NameFamily.Candidate]]
    public var examples: [String]
    public var guidance: String
    public var maxWords: Int
    /// The year of the destination's dated folder, for parts that follow it.
    public var folderYear: Int?

    public init(text: NamingText, dates: [DateCandidate], families allFamilies: [NameFamily], examples: [String],
                guidance: String, maxWords: Int, folderYear: Int? = nil, familyLimit: Int = 10, candidateLimit: Int = 12) {
        self.text = text
        self.dates = dates
        self.allFamilies = allFamilies
        families = NameFamily.ranked(allFamilies, for: text.text, limit: familyLimit)
        var candidates: [NameFamily.Kind: [NameFamily.Candidate]] = [:]
        for family in families {
            for part in family.parts {
                // Asked where the rule may give no value for this document.
                switch part.rule {
                case .dateYear?, .dateMonth?: if family.hasDate { continue }
                case .folderYear?: if folderYear != nil { continue }
                default: break
                }
                for candidate in NameFamily.candidates(for: part, in: text.text)
                where !(candidates[part.kind] ?? []).contains(where: { $0.value == candidate.value }) {
                    candidates[part.kind, default: []].append(candidate)
                }
            }
        }
        self.candidates = candidates.mapValues { Array($0.prefix(candidateLimit)) }.filter { !$0.value.isEmpty }
        self.examples = examples
        self.guidance = guidance
        self.maxWords = maxWords
        self.folderYear = folderYear
    }

    /// The kinds of part asked about, in a fixed order.
    public var partKinds: [NameFamily.Kind] { NameFamily.Kind.allCases.filter { candidates[$0] != nil } }

    /// The keys the answer has.
    public var keys: [String] {
        ["title", "sender", "kind", "date"] + (families.isEmpty ? [] : ["family"]) + partKinds.map(\.rawValue)
    }

    /// The choices for the date: the candidates' ISO dates and "none".
    public var dateChoices: [String] { dates.map(\.iso) + ["none"] }
    public var familyChoices: [String] { families.indices.map { String($0 + 1) } + ["none"] }
    public func choices(_ kind: NameFamily.Kind) -> [String] { (candidates[kind] ?? []).map { shown($0) } + ["none"] }

    /// A candidate as the extractor sees it: a month by its name.
    func shown(_ candidate: NameFamily.Candidate) -> String {
        switch candidate.kind {
        case .month: DateSlot.english[Int(candidate.value)! - 1]
        case .quarter: "Q" + candidate.value
        default: candidate.value
        }
    }

    static let partQuestions: [NameFamily.Kind: String] = [
        .number: "number: for the family you chose, the number from the list that its names hold, such as an invoice, account, or check number; none if it is not on the list.",
        .year: "year: for the family you chose, the year from the list that the document is about, such as a tax year; none if unclear.",
        .quarter: "quarter: for the family you chose, the quarter from the list that the document is about; none if unclear.",
        .month: "month: for the family you chose, the month from the list that the document is for, such as the month a payment covers; none if unclear.",
    ]

    public var instructions: String {
        var lines = [
            "You help file scanned documents. You read the text of one document, recognized from a scan, and answer questions about it from the text alone.",
            "title: what the document is about, in at most \(maxWords) words, in the language of the document. Do not include the date or the sender.",
            "sender: the person, company, or office the document is from, as written in the text; none if the text does not say.",
            "kind: one or two words for the kind of document, such as letter, invoice, statement, receipt, notice, contract, or form.",
            "date: the date the document was written or issued, chosen from the dates found in the text; none if none of them dates the document. A due date or a date of service is not the document's date unless nothing else is.",
        ]
        if !families.isEmpty {
            lines.append("family: the number of the family of existing file names this document belongs to, where its names are made the same way as for documents like this one; none if the document is of another kind or from another sender. Choose none when in doubt.")
        }
        for kind in partKinds { lines.append(Self.partQuestions[kind]!) }
        let guidance = guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        if !guidance.isEmpty { lines.append("The user adds: " + guidance) }
        return lines.joined(separator: "\n")
    }

    /// The question. The plain form ends with the line format to answer in.
    public func prompt(plain: Bool) -> String {
        var parts = ["Document text:\n\"\"\"\n" + text.text + "\n\"\"\""]
        if dates.isEmpty {
            parts.append("Dates found in the text: none.")
        } else {
            parts.append("Dates found in the text:\n" + dates.map { date in
                "- \(date.iso) (page \(date.page)\(date.top ? ", top of the page" : ""))"
            }.joined(separator: "\n"))
        }
        if !examples.isEmpty {
            parts.append("Names of other documents in the same folder, for the wording of titles:\n"
                + examples.map { "- " + $0 }.joined(separator: "\n"))
        }
        if !families.isEmpty {
            parts.append("Families of existing file names:\n" + families.enumerated().map { index, family in
                "\(index + 1). \(family.skeleton) (\(family.members) names, such as \(family.newest))"
            }.joined(separator: "\n"))
        }
        let plural: [NameFamily.Kind: String] = [.number: "Numbers", .year: "Years", .quarter: "Quarters", .month: "Months"]
        for kind in partKinds {
            parts.append("\(plural[kind]!) found in the text:\n" + candidates[kind]!.map { candidate in
                "- \(shown(candidate)) (in the line: \(candidate.line))"
            }.joined(separator: "\n"))
        }
        if plain {
            var format = ["title: <title>", "sender: <sender or none>", "kind: <kind>", "date: <a date from the list, or none>"]
            if !families.isEmpty { format.append("family: <a family number, or none>") }
            for kind in partKinds { format.append("\(kind.rawValue): <a \(kind.rawValue) from the list, or none>") }
            parts.append("Answer with exactly these lines and nothing else:\n" + format.joined(separator: "\n"))
        } else {
            parts.append("Answer the fields.")
        }
        return parts.joined(separator: "\n\n")
    }

    /// The answer, checked: a date, family, or part that is not on its list
    /// counts as none, and a family whose parts cannot all be filled does
    /// not apply.
    public struct Resolved: Equatable, Sendable {
        public var title: String?
        public var sender: String?
        public var kind: String?
        public var date: DateCandidate?
        public var family: NameFamily?
        /// The family's name for this document.
        public var familyName: String?
        /// Why a family the extractor chose was set aside.
        public var familySetAside: String?
    }

    public func resolve(_ answer: NameAnswer, scanDate: Date, calendar: Calendar) -> Resolved {
        func field(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                  !["none", "unknown", "n/a", "-", "null", "<none>"].contains(value.lowercased()) else { return nil }
            return value
        }
        /// A list position written as 2, 2., #2, (2), or [2].
        func position(_ value: String?, count: Int) -> Int? {
            guard count > 0, let value = field(value) else { return nil }
            let digits = value.trimmingCharacters(in: CharacterSet(charactersIn: "#.()[] "))
            guard let number = Int(digits), (1...count).contains(number) else { return nil }
            return number - 1
        }
        var resolved = Resolved(title: field(answer["title"]), sender: field(answer["sender"]), kind: field(answer["kind"]))
        if let value = field(answer["date"]) {
            let iso = value.prefix(10)
            resolved.date = dates.first { $0.iso == iso } ?? position(value, count: dates.count).map { dates[$0] }
        }
        guard let index = position(answer["family"], count: families.count) else { return resolved }
        let family = families[index]
        if !family.isSupported(by: text.text, among: allFamilies, offered: families) {
            resolved.familySetAside = "the text does not show more of its own words than of another family's"
            return resolved
        }
        let date = resolved.date?.date(calendar: calendar) ?? scanDate
        var fill = NameFamily.Fill(date: date, folderYear: folderYear)
        for kind in family.open(fill, calendar: calendar) {
            let part = family.part(kind)!
            let own = NameFamily.candidates(for: part, in: text.text)
            if kind == .number, let evident = family.evidentNumber(in: own) {
                fill.picked[kind] = evident
                continue
            }
            guard let value = field(answer[kind.rawValue]) else { continue }
            let offered = candidates[kind] ?? []
            let chosen = offered.first { shown($0).lowercased() == value.lowercased() || $0.value == value }
                ?? position(value, count: offered.count).map { offered[$0] }
                ?? (kind == .number ? offered.first { $0.value == value.filter(\.isNumber) } : nil)
            if let chosen, own.contains(where: { $0.value == chosen.value }) { fill.picked[kind] = chosen.value }
        }
        guard let name = family.name(fill, calendar: calendar) else {
            resolved.familySetAside = "a part is not in the text"
            return resolved
        }
        resolved.family = family
        resolved.familyName = name
        return resolved
    }
}
