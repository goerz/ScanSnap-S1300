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
/// list of dates it chooses from. Families are not offered: a family
/// applies by the share of the destination's names alone (`dominant`).
public struct NamingRequest: Sendable {
    public var text: NamingText
    public var dates: [DateCandidate]
    /// The family that names the document if its parts can be filled: the
    /// destination's dominant family, if any.
    public var family: NameFamily?
    public var examples: [String]
    public var guidance: String
    public var maxWords: Int
    /// The year of the destination's dated folder, for parts that follow it.
    public var folderYear: Int?
    /// The document's language by name ("English"), when the extractor has
    /// found it. Without it the title is asked for "in the language of the
    /// document", which a stray glyph can turn: Vision read a logo as a
    /// Japanese character, and the model then wrote the title of an English
    /// letter in Japanese.
    public var language: String?
    /// The languages the document may be in, as BCP 47 tags (`ocr.languages`
    /// when it is a list); empty for any.
    public var languages: [String] = []

    /// - Parameters:
    ///   - families: the destination's families.
    ///   - names: how many names were read for the destination.
    public init(text: NamingText, dates: [DateCandidate], families: [NameFamily], names: Int, examples: [String],
                guidance: String, maxWords: Int, folderYear: Int? = nil) {
        self.text = text
        self.dates = dates
        family = NameFamily.dominant(families, names: names)
        self.examples = examples
        self.guidance = guidance
        self.maxWords = maxWords
        self.folderYear = folderYear
    }

    /// The keys the answer has.
    public var keys: [String] { ["title", "sender", "kind", "date"] }

    /// The choices for the date: the candidates' ISO dates and "none".
    public var dateChoices: [String] { dates.map(\.iso) + ["none"] }

    public var instructions: String {
        var lines = [
            "You help file scanned documents. You read the text of one document, recognized from a scan, and answer questions about it from the text alone.",
            "title: what the document is about, in at most \(maxWords) words, in \(language ?? "the language of the document"). Do not include the date or the sender.",
            "sender: the person, company, or office the document is from, as written in the text; none if the text does not say.",
            "kind: one or two words for the kind of document, such as letter, invoice, statement, receipt, notice, contract, or form.",
            "date: the date the document was written or issued, chosen from the dates found in the text; none if none of them dates the document. A due date or a date of service is not the document's date unless nothing else is.",
        ]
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
        if plain {
            let format = ["title: <title>", "sender: <sender or none>", "kind: <kind>", "date: <a date from the list, or none>"]
            parts.append("Answer with exactly these lines and nothing else:\n" + format.joined(separator: "\n"))
        } else {
            parts.append("Answer the fields.")
        }
        return parts.joined(separator: "\n\n")
    }

    /// The answer, checked: a date that is not on its list counts as none.
    /// The dominant family applies when each of its parts is filled by its
    /// rule, or, for a number, by the one number in the text that begins
    /// like the series' numbers.
    public struct Resolved: Equatable, Sendable {
        public var title: String?
        public var sender: String?
        public var kind: String?
        public var date: DateCandidate?
        public var family: NameFamily?
        /// The family's name for this document.
        public var familyName: String?
        /// Why the dominant family did not apply.
        public var familySetAside: String?
    }

    /// The answer's fields. With `isWord`, words printed in capitals for
    /// emphasis are put in title case (`NameBuilder.unshouted`).
    public func resolve(_ answer: NameAnswer, scanDate: Date, calendar: Calendar,
                        isWord: ((String) -> Bool)? = nil) -> Resolved {
        func field(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                  !["none", "unknown", "n/a", "-", "null", "<none>"].contains(value.lowercased()) else { return nil }
            guard let isWord else { return value }
            return NameBuilder.unshouted(value, isWord: isWord)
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
        guard let family else { return resolved }
        let date = resolved.date?.date(calendar: calendar) ?? scanDate
        var fill = NameFamily.Fill(date: date, folderYear: folderYear)
        for kind in family.open(fill, calendar: calendar) where kind == .number {
            let part = family.part(kind)!
            if let evident = family.evidentNumber(in: NameFamily.candidates(for: part, in: text.text)) {
                fill.picked[kind] = evident
            }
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
