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

    public init(documentDate: Date? = nil, scanDate: Date, title: String? = nil, sender: String? = nil,
                kind: String? = nil, pages: Int, profile: String) {
        self.documentDate = documentDate
        self.scanDate = scanDate
        self.title = title
        self.sender = sender
        self.kind = kind
        self.pages = pages
        self.profile = profile
    }
}

/// Fills the `[name]` templates. The template assembles the name; fields
/// only supply words, so the format never depends on where they came from.
public struct NameBuilder: Sendable {
    public let settings: Settings.Name
    public var timeZone: TimeZone

    public init(settings: Settings.Name, timeZone: TimeZone = .current) {
        self.settings = settings
        self.timeZone = timeZone
    }

    /// The template, or the fallback when the template has a field without
    /// a value. `counter` fills `{n}`; without one, `{n}` is 1.
    public func name(_ fields: NameFields, counter: Int? = nil) -> (name: String, template: NameTemplate) {
        if let name = render(settings.template, fields, counter: counter) {
            return (name, settings.template)
        }
        // The fallback has only fields that are always known.
        return (render(settings.fallback, fields, counter: counter) ?? "scan", settings.fallback)
    }

    /// Nil when a field of the template has no value.
    public func render(_ template: NameTemplate, _ fields: NameFields, counter: Int?) -> String? {
        var result = ""
        for part in template.parts {
            switch part {
            case let .literal(text):
                result += text
            case let .field(field):
                guard let value = value(field, fields, counter: counter) else { return nil }
                result += value
            }
        }
        let safe = Self.safeFileName(result, ascii: settings.ascii)
        return safe.isEmpty ? nil : safe
    }

    func value(_ field: NameTemplate.Field, _ fields: NameFields, counter: Int?) -> String? {
        switch field {
        case .date: strftime(settings.dateFormat, fields.documentDate ?? fields.scanDate)
        case .scan_date: strftime(settings.dateFormat, fields.scanDate)
        case .scan_time: strftime(settings.timeFormat, fields.scanDate)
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

    /// An extracted field: at most `max_words` words, joined by the
    /// separator. Nil when nothing usable is left.
    func words(_ text: String?) -> String? {
        guard var text else { return nil }
        if settings.ascii { text = Self.ascii(text) }
        let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "/" || $0 == ":" || $0 == "_" })
            .map { String($0).filter { !Self.unsafe.contains($0) && !$0.isNewline } }
            .filter { !$0.isEmpty }
            .prefix(settings.maxWords)
        return words.isEmpty ? nil : words.joined(separator: settings.separator)
    }

    func strftime(_ format: String, _ date: Date) -> String {
        var seconds = time_t(date.timeIntervalSince1970.rounded(.down))
        var parts = tm()
        // tm in the builder's time zone.
        let offset = timeZone.secondsFromGMT(for: date)
        seconds += time_t(offset)
        gmtime_r(&seconds, &parts)
        var buffer = [CChar](repeating: 0, count: 256)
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
