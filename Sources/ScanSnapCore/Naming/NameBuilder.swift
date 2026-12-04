// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The values a name template is filled from.
public struct NameFields: Sendable, Equatable {
    /// The document's own date, when the extractor found one.
    public var documentDate: Date?
    /// When the scan was taken: the time of the first sheet, so the name
    /// proposed during the session is the name saved.
    public var scanDate: Date
    public var title: String?
    public var sender: String?
    public var kind: String?
    public var pages: Int
    public var profile: String
    /// For `{folder_year}` in rules.
    public var folderYear: Int?

    public init(documentDate: Date? = nil, scanDate: Date, title: String? = nil, sender: String? = nil,
                kind: String? = nil, pages: Int, profile: String, folderYear: Int? = nil) {
        self.folderYear = folderYear
        self.documentDate = documentDate
        self.scanDate = scanDate
        self.title = title
        self.sender = sender
        self.kind = kind
        self.pages = pages
        self.profile = profile
    }
}

/// Assembles names. The fields only supply words; the form comes from the
/// destination folder's convention where it settles one, from the profile
/// otherwise, so the format never depends on where the words came from.
public struct NameBuilder: Sendable {
    public let settings: Settings.Name
    public var timeZone: TimeZone
    /// The form of the names in the destination (`name.follow`).
    public var convention: NameConvention?

    public init(settings: Settings.Name, timeZone: TimeZone = .current, convention: NameConvention? = nil) {
        self.settings = settings
        self.timeZone = timeZone
        self.convention = convention.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Where a name's form came from.
    public enum Form: Equatable, Sendable {
        /// The folder's convention, with the date's place settled.
        case folder
        /// The template, with whatever the folder settles applied to it.
        case template
        case fallback
    }

    /// The name: in the folder's form when the folder settles where the
    /// date stands, else from the template; the fallback when the document
    /// gave no words for it. `counter` fills `{n}`; without one, `{n}` is 1.
    public func name(_ fields: NameFields, counter: Int? = nil) -> (name: String, template: NameTemplate) {
        let (name, form) = proposal(fields, counter: counter)
        return (name, form == .fallback ? settings.fallback : settings.template)
    }

    public func proposal(_ fields: NameFields, counter: Int? = nil) -> (name: String, form: Form) {
        if let convention, let position = convention.datePosition {
            if let description = words(fields.title) {
                let date = strftime(convention.dateFormat ?? settings.dateFormat, fields.documentDate ?? fields.scanDate)
                let separator = convention.dateSeparator ?? settings.separator
                let name = switch position {
                case .start: date + separator + description
                case .end: description + separator + date
                case .none: description
                }
                let safe = Self.safeFileName(name, ascii: settings.ascii)
                if !safe.isEmpty { return (safe, .folder) }
            }
        } else if let name = render(settings.template, fields, counter: counter) {
            return (name, .template)
        }
        // The fallback has only fields that are always known, in its own form.
        var plain = self
        plain.convention = nil
        return (plain.render(settings.fallback, fields, counter: counter) ?? "scan", .fallback)
    }

    /// Nil when a field of the template has no value.
    public func render(_ template: NameTemplate, _ fields: NameFields, counter: Int?) -> String? {
        var result = ""
        for part in template.parts {
            switch part {
            case let .literal(text):
                result += text
            case let .field(field, format):
                guard let value = value(field, fields, counter: counter, format: format) else { return nil }
                result += value
            }
        }
        let safe = Self.safeFileName(result, ascii: settings.ascii)
        return safe.isEmpty ? nil : safe
    }

    func value(_ field: NameTemplate.Field, _ fields: NameFields, counter: Int?, format: String? = nil) -> String? {
        switch field {
        case .date: strftime(format ?? convention?.dateFormat ?? settings.dateFormat, fields.documentDate ?? fields.scanDate)
        case .scan_date: strftime(format ?? settings.dateFormat, fields.scanDate)
        case .scan_time: strftime(format ?? settings.timeFormat, fields.scanDate)
        case .folder_year: fields.folderYear.map(String.init)
        case .title: words(fields.title)
        case .sender: words(fields.sender)
        case .kind: words(fields.kind)
        case .pages: String(fields.pages)
        case .profile: fields.profile
        case .n: counterText(counter ?? 1)
        }
    }

    public func counterText(_ counter: Int) -> String {
        let digits = String(counter)
        return String(repeating: "0", count: max(0, settings.counterDigits - digits.count)) + digits
    }

    /// `text` with the words printed in capitals for emphasis in title
    /// case: "SUMMARY OF BENEFITS FOR Northwind 403(b) Plan"
    /// becomes "Summary of Benefits for Northwind 403(b) Plan". A word in capitals is an
    /// ordinary one, and changes, when it has three letters or more and
    /// `isWord` knows it in lowercase, so that acronyms (IRS, USPS, HOA),
    /// which a word list does not have, stay. A function word (FOR, THE,
    /// AND) changes to lowercase, or is capitalized at the start; one of
    /// two letters (OF, OR, IN) only next to another word in capitals, so
    /// that "Portland OR" stays. Other two-letter words stay (IT, US).
    /// Letters next to a digit, as in W2 or 401K, are left alone.
    public static func unshouted(_ text: String, isWord: (String) -> Bool) -> String {
        // The runs of letters, with the characters between them.
        var runs: [(text: String, letters: Bool)] = []
        for c in text {
            let letter = c.isLetter
            if let last = runs.last, last.letters == letter {
                runs[runs.count - 1].text.append(c)
            } else {
                runs.append((String(c), letter))
            }
        }
        func touchesDigit(_ i: Int) -> Bool {
            (i > 0 && runs[i - 1].text.last!.isNumber) || (i + 1 < runs.count && runs[i + 1].text.first!.isNumber)
        }
        let shouted = runs.indices.map { i in
            runs[i].letters && runs[i].text.count >= 2 && !runs[i].text.contains(where: \.isLowercase) && !touchesDigit(i)
        }
        let words = runs.indices.filter { runs[$0].letters }
        var result = runs.map(\.text)
        for (n, i) in words.enumerated() where shouted[i] {
            let lower = runs[i].text.lowercased()
            let neighbors = [n > 0 ? words[n - 1] : nil, n + 1 < words.count ? words[n + 1] : nil].compactMap { $0 }
            if NameConvention.minorWords.contains(lower), lower.count >= 3 || neighbors.contains(where: { shouted[$0] }) {
                result[i] = n == 0 ? lower.prefix(1).uppercased() + lower.dropFirst() : lower
            } else if lower.count >= 3, isWord(lower) {
                result[i] = lower.prefix(1).uppercased() + lower.dropFirst()
            }
        }
        return result.joined()
    }

    /// An extracted field: at most `max_words` words, capitalized and
    /// joined as the folder does, or by the profile's separator. Nil when
    /// nothing usable is left.
    func words(_ text: String?) -> String? {
        guard var text else { return nil }
        if settings.ascii { text = Self.ascii(text) }
        var words = text.split(whereSeparator: { $0.isWhitespace || $0 == "/" || $0 == ":" || $0 == "_" })
            .map { String($0).filter { !Self.unsafe.contains($0) && !$0.isNewline } }
            .filter { !$0.isEmpty }
            .prefix(settings.maxWords)
            .map { $0 }
        guard !words.isEmpty else { return nil }
        let separator = convention?.wordSeparator ?? settings.separator
        func capitalized(_ word: String) -> String { word.prefix(1).uppercased() + word.dropFirst() }
        // A field of two or more words all in capitals (a heading printed
        // so) is not a run of acronyms: where words are capitalized, it
        // becomes "Spring Sale". One word in capitals among others stays.
        let shouting = words.count >= 2 && words.allSatisfy { word in
            word.contains(where: \.isLetter) && word == word.uppercased()
        }
        if shouting, convention?.capitalization == .title || (convention?.capitalization == nil && separator.isEmpty) {
            words = words.map { $0.lowercased() }
        }
        switch convention?.capitalization {
        case .lower?: words = words.map { $0.lowercased() }
        case .upper?: words = words.map { $0.uppercased() }
        case .title?:
            words = words.enumerated().map { index, word in
                index > 0 && NameConvention.minorWords.contains(word.lowercased()) ? word.lowercased() : capitalized(word)
            }
        case .sentence?: words[0] = capitalized(words[0])
        case nil:
            // Words joined by nothing are told apart by their capitals.
            if separator.isEmpty { words = words.map(capitalized) }
        }
        return words.joined(separator: separator)
    }

    public func strftime(_ format: String, _ date: Date) -> String {
        var seconds = time_t(date.timeIntervalSince1970.rounded(.down))
        var parts = tm()
        // tm in the builder's time zone.
        let offset = timeZone.secondsFromGMT(for: date)
        seconds += time_t(offset)
        gmtime_r(&seconds, &parts)
        var buffer = [CChar](repeating: 0, count: 256)
        // The process never calls setlocale, so the C library formats in
        // the C locale: month and day names in English, whatever the
        // system's language, and a name does not depend on it.
        let count = Darwin.strftime(&buffer, buffer.count, format, &parts)
        return Self.safeFileName(String(decoding: buffer[0..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self), ascii: false)
    }

    static let unsafe: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "%"]

    /// Letters with diacritics become plain letters, other scripts are
    /// transliterated, and what is still not ASCII is dropped.
    static func ascii(_ text: String) -> String {
        let sharp = text.replacingOccurrences(of: "ß", with: "ss")
        let latin = sharp.applyingTransform(.toLatin, reverse: false) ?? sharp
        let plain = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        return String(plain.unicodeScalars.filter(\.isASCII).map(Character.init))
    }

    /// No path separators, no characters Finder or shells trip over, no
    /// control characters, no leading dot, and no trailing dots or spaces.
    public static func safeFileName(_ name: String, ascii: Bool) -> String {
        var text = ascii ? Self.ascii(name) : name
        text = String(text.filter { !unsafe.contains($0) && !$0.isNewline && !($0.asciiValue.map { $0 < 0x20 } ?? false) })
        while text.hasPrefix(".") || text.hasPrefix(" ") { text.removeFirst() }
        while text.hasSuffix(".") || text.hasSuffix(" ") { text.removeLast() }
        return text
    }
}

extension NameFields {
    /// The fields without what the document does not support: a sender
    /// whose words do not all occur in `text`, and numbers in the title or
    /// kind that do not occur in it. Case and diacritics do not count.
    public func checked(against text: String) -> NameFields {
        let known = Set(Self.tokens(text))
        let digits = Set(Self.tokens(text).map { $0.filter(\.isNumber) }.filter { !$0.isEmpty })
        var result = self
        if let sender {
            let significant = Self.tokens(sender).filter { $0.count > 1 && !NameConvention.minorWords.contains($0) }
            if significant.isEmpty || !significant.allSatisfy(known.contains) { result.sender = nil }
        }
        func numbersChecked(_ field: String?) -> String? {
            guard let field else { return nil }
            let kept = field.split(whereSeparator: \.isWhitespace).filter { word in
                let number = word.filter(\.isNumber)
                return number.isEmpty || digits.contains(number)
            }
            return kept.isEmpty ? nil : kept.joined(separator: " ")
        }
        result.title = numbersChecked(title)
        result.kind = numbersChecked(kind)
        return result
    }

    /// Lowercase words without diacritics; digits stay in their words,
    /// and separators within numbers (12.345,67 or 2026-12-03) are dropped.
    static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var tokens: [String] = []
        var current = ""
        let characters = Array(folded)
        for (index, c) in characters.enumerated() {
            if c.isLetter || c.isNumber {
                current.append(c)
            } else if ".,-/".contains(c), current.last?.isNumber ?? false,
                      index + 1 < characters.count, characters[index + 1].isNumber {
                continue
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
