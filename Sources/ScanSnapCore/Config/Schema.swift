// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The kind of value a setting takes, which decides how it is validated.
public enum SettingKind: Sendable {
    case string
    case path
    case bool
    case choice([String])
    case integerChoice([Int64])
    case integer(ClosedRange<Int64>)
    case number(ClosedRange<Double>)
    case length
    case paperSize
    case paperSizeList
    case rotation
    case ocrPages
    case languages
    case keepRaw
    /// A name template. `alwaysKnown` restricts it to fields that never fail.
    case template(alwaysKnown: Bool)
    case separator

    /// The allowed values, for error messages.
    public var allowed: String {
        switch self {
        case .string: return "a string"
        case .path: return "a path (string)"
        case .bool: return "true or false"
        case let .choice(c): return c.map { "\"\($0)\"" }.joined(separator: ", ")
        case let .integerChoice(c): return c.map(String.init).joined(separator: ", ")
        case let .integer(r):
            return r.upperBound == .max ? "an integer from \(r.lowerBound)" : "an integer from \(r.lowerBound) to \(r.upperBound)"
        case let .number(r):
            return r.upperBound == .infinity
                ? "a number from \(TOMLValue.formatFloat(r.lowerBound))"
                : "a number from \(TOMLValue.formatFloat(r.lowerBound)) to \(TOMLValue.formatFloat(r.upperBound))"
        case .length:
            return "a length such as \"10mm\", \"1.5cm\", \"0.25in\", \"12pt\", or \"0\""
        case .paperSize:
            return "\"auto\", " + PaperSize.names.map { "\"\($0)\"" }.joined(separator: ", ")
                + ", or \"WIDTH x HEIGHT\" such as \"100mm x 148mm\""
        case .paperSizeList:
            return "a list of sizes, each a name (" + PaperSize.names.map { "\"\($0)\"" }.joined(separator: ", ")
                + ") or \"WIDTH x HEIGHT\" such as \"6in x 2.75in\""
        case .rotation: return "\"auto\", 0, 90, 180, 270"
        case .ocrPages: return "\"all\", \"first\", or a page count from 1"
        case .languages: return "\"auto\" or a list of BCP 47 tags such as [\"en-US\", \"de-DE\"]"
        case .keepRaw: return "\"always\", \"never\", or a duration such as \"12h\", \"30d\", \"2w\""
        case let .template(alwaysKnown):
            let fields = NameTemplate.Field.profileFields.filter { !alwaysKnown || $0.isAlwaysKnown }
            return "a template using " + fields.map { "{\($0.rawValue)}" }.joined(separator: ", ")
                + "; a date field may carry a format, as in {date:%Y-%m}"
        case .separator: return "a string without \"/\""
        }
    }

    /// What is wrong with a size name or a custom size, or nil. A sheet
    /// snaps to a `page.snap` size fed either way round (`eitherWay`), so
    /// there only its shorter side has to fit the scanner's width.
    static func sizeProblem(_ s: String, eitherWay: Bool = false) -> String? {
        if PaperSize.named(s) != nil { return nil }
        guard var size = PaperSize(custom: s) else { return "invalid size \"\(s)\"" }
        if eitherWay && size.width.millimeters > size.height.millimeters {
            size = PaperSize(width: size.height, height: size.width)
        }
        if size.width.millimeters > PaperSize.maxWidth.millimeters + 0.05 {
            return "\(size.width) is wider than the scanner's \(PaperSize.maxWidth)"
        }
        if size.height.millimeters > PaperSize.maxHeight.millimeters + 0.05 {
            return "\(size.height) is longer than the scanner's \(PaperSize.maxHeight)"
        }
        return nil
    }

    /// Checks a value and returns it in normal form (an integer given for a
    /// number becomes a float), or a message saying what is wrong.
    public func validate(_ value: TOMLValue) -> Result<TOMLValue, SettingsError.Problem> {
        func bad(_ why: String? = nil) -> Result<TOMLValue, SettingsError.Problem> {
            .failure(.init(message: why ?? "invalid value \(value.tomlLiteral)", allowed: allowed))
        }
        func wrongType() -> Result<TOMLValue, SettingsError.Problem> {
            bad("expected \(expectedType), got \(value.typeName) \(value.tomlLiteral)")
        }
        switch self {
        case .string:
            guard case .string = value else { return wrongType() }
            return .success(value)
        case .path:
            guard case let .string(s) = value else { return wrongType() }
            return s.isEmpty ? bad("the path is empty") : .success(value)
        case .bool:
            guard case .bool = value else { return wrongType() }
            return .success(value)
        case let .choice(choices):
            guard case let .string(s) = value else { return wrongType() }
            return choices.contains(s) ? .success(value) : bad()
        case let .integerChoice(choices):
            guard case let .integer(i) = value else { return wrongType() }
            return choices.contains(i) ? .success(value) : bad()
        case let .integer(range):
            guard case let .integer(i) = value else { return wrongType() }
            return range.contains(i) ? .success(value) : bad()
        case let .number(range):
            let d: Double
            switch value {
            case let .integer(i): d = Double(i)
            case let .float(f): d = f
            default: return wrongType()
            }
            return range.contains(d) ? .success(.float(d)) : bad()
        case .length:
            if case .integer(0) = value { return .success(.string("0")) }
            guard case let .string(s) = value else { return wrongType() }
            return Length(parsing: s) == nil ? bad() : .success(value)
        case .paperSize:
            guard case let .string(s) = value else { return wrongType() }
            if s == "auto" { return .success(value) }
            if let why = Self.sizeProblem(s) { return bad(why) }
            return .success(value)
        case .paperSizeList:
            guard case let .array(items) = value else { return wrongType() }
            for item in items {
                guard case let .string(s) = item else { return bad("invalid size \(item.tomlLiteral) in the list") }
                if let why = Self.sizeProblem(s, eitherWay: true) { return bad("\(why) in the list") }
            }
            return .success(value)
        case .rotation:
            switch value {
            case .string("auto"): return .success(value)
            case let .integer(i) where [0, 90, 180, 270].contains(i): return .success(value)
            case .string, .integer: return bad()
            default: return wrongType()
            }
        case .ocrPages:
            switch value {
            case .string("all"), .string("first"): return .success(value)
            case let .integer(i) where i >= 1: return .success(value)
            case .string, .integer: return bad()
            default: return wrongType()
            }
        case .languages:
            switch value {
            case .string("auto"): return .success(value)
            case .string: return bad()
            case let .array(items):
                if items.isEmpty { return bad("the list is empty") }
                for item in items {
                    guard case let .string(s) = item, Self.isLanguageTag(s) else {
                        return bad("invalid language tag \(item.tomlLiteral)")
                    }
                }
                return .success(value)
            default: return wrongType()
            }
        case .keepRaw:
            guard case let .string(s) = value else { return wrongType() }
            if s == "always" || s == "never" || TimeSpan(parsing: s) != nil { return .success(value) }
            return bad()
        case let .template(alwaysKnown):
            guard case let .string(s) = value else { return wrongType() }
            let template: NameTemplate
            do {
                template = try NameTemplate(parsing: s)
            } catch {
                return bad(error.message)
            }
            if alwaysKnown, let f = template.fields.first(where: { !$0.isAlwaysKnown }) {
                return bad("{\(f.rawValue)} can be missing, and the fallback has to work without the document")
            }
            return .success(value)
        case .separator:
            guard case let .string(s) = value else { return wrongType() }
            return s.contains("/") ? bad() : .success(value)
        }
    }

    private var expectedType: String {
        switch self {
        case .bool: "a boolean"
        case .integerChoice, .integer: "an integer"
        case .number: "a number"
        case .paperSizeList: "an array"
        case .rotation: "\"auto\" or an integer"
        case .ocrPages: "a string or an integer"
        case .languages: "\"auto\" or an array"
        default: "a string"
        }
    }

    static func isLanguageTag(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, (2...3).contains(first.count),
              first.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return false }
        return parts.dropFirst().allSatisfy { p in
            (1...8).contains(p.count) && p.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
    }
}

/// One profile key, its kind, and its built-in default.
public struct SettingKey: Sendable {
    public enum Default: Sendable {
        case value(TOMLValue)
        /// Takes the resolved value of another key unless set itself.
        case follows(String)
    }

    /// The dotted path: `description`, `scan.sides`, `output.pdf.quality`.
    public let path: String
    public let kind: SettingKind
    public let defaultValue: Default

    public var section: String {
        guard let dot = path.lastIndex(of: ".") else { return "" }
        return String(path[..<dot])
    }

    public var name: String {
        guard let dot = path.lastIndex(of: ".") else { return path }
        return String(path[path.index(after: dot)...])
    }
}

/// Every profile key, in the order `--show-config` prints them.
public enum Schema {
    private static func key(_ path: String, _ kind: SettingKind, _ value: TOMLValue) -> SettingKey {
        SettingKey(path: path, kind: kind, defaultValue: .value(value))
    }

    public static let keys: [SettingKey] = [
        key("description", .string, .string("")),

        key("scan.sides", .choice(["duplex", "front", "back"]), .string("duplex")),
        key("scan.resolution", .integerChoice([150, 200, 300, 600]), .integer(300)),
        key("scan.duplex_order", .choice(["normal", "swapped"]), .string("normal")),
        key("scan.multifeed", .choice(["off", "length"]), .string("length")),
        key("scan.multifeed_tolerance", .length, .string("10mm")),
        key("scan.finish_on_close", .bool, .bool(true)),

        key("page.size", .paperSize, .string("auto")),
        key("page.snap", .paperSizeList, .array(["letter", "legal", "a4", "a5"].map { .string($0) })),
        key("page.snap_tolerance", .length, .string("4mm")),
        key("page.crop", .bool, .bool(true)),
        key("page.deskew", .choice(["off", "edges", "text", "auto"]), .string("auto")),
        key("page.dewarp", .bool, .bool(false)),
        key("page.rotate", .rotation, .string("auto")),
        SettingKey(path: "page.rotate_back", kind: .rotation, defaultValue: .follows("page.rotate")),
        key("page.blank", .choice(["auto", "keep", "drop"]), .string("auto")),
        key("page.blank_threshold", .number(0...1), .float(0.0001)),

        key("image.mode", .choice(["auto", "color", "gray", "mono"]), .string("auto")),
        key("image.depth", .integerChoice([8, 4, 2]), .integer(8)),
        key("image.background", .choice(["auto", "white", "keep"]), .string("auto")),
        key("image.binarize", .choice(["adaptive", "fixed"]), .string("adaptive")),
        key("image.threshold", .integer(0...255), .integer(165)),
        key("image.brightness", .integer(-5...5), .integer(0)),
        key("image.text_contrast", .bool, .bool(false)),
        key("image.bleed_through", .bool, .bool(false)),
        key("image.despeckle", .integer(0...Int64.max), .integer(6)),
        key("image.streaks", .bool, .bool(true)),
        key("image.dust", .bool, .bool(false)),
        key("image.edge_fill", .length, .string("1mm")),
        key("image.gamma", .number(0.1...10), .float(1.0)),

        key("ocr.enabled", .bool, .bool(true)),
        key("ocr.languages", .languages, .string("auto")),
        key("ocr.pages", .ocrPages, .string("all")),
        key("ocr.sidecar", .choice(["off", "txt", "md"]), .string("off")),
        key("ocr.refine", .choice(["off", "math"]), .string("off")),

        key("output.format", .choice(["pdf", "jpeg", "tiff", "png"]), .string("pdf")),
        key("output.directory", .path, .string(".")),
        key("output.split", .integer(0...Int64.max), .integer(0)),
        key("output.overwrite", .bool, .bool(false)),
        key("output.keep_raw", .keepRaw, .string("30d")),
        key("output.open", .bool, .bool(false)),
        key("output.pdf.color_compression", .choice(["jpeg", "flate"]), .string("jpeg")),
        key("output.pdf.quality", .integer(1...100), .integer(80)),
        key("output.pdf.mono_compression", .choice(["g4", "flate"]), .string("g4")),
        key("output.pdf.metadata", .bool, .bool(true)),
        key("output.jpeg.quality", .integer(1...100), .integer(90)),
        key("output.tiff.compression", .choice(["lzw", "zip", "jpeg", "none"]), .string("lzw")),

        key("name.template", .template(alwaysKnown: false), .string("{date}_{title}")),
        key("name.follow", .bool, .bool(true)),
        key("name.fallback", .template(alwaysKnown: true), .string("{scan_date}-{scan_time}")),
        key("name.extract", .bool, .bool(true)),
        key("name.examples", .integer(0...Int64.max), .integer(20)),
        key("name.instructions", .string, .string("")),
        key("name.date_format", .string, .string("%Y-%m-%d")),
        key("name.time_format", .string, .string("%H-%M-%S")),
        key("name.separator", .separator, .string("_")),
        key("name.max_words", .integer(1...Int64.max), .integer(6)),
        key("name.ascii", .bool, .bool(true)),
        key("name.counter_digits", .integer(1...9), .integer(3)),
        key("name.rules", .bool, .bool(true)),
    ]

    public static let byPath: [String: SettingKey] = Dictionary(uniqueKeysWithValues: keys.map { ($0.path, $0) })

    /// The tables a profile may contain, in print order. `""` is the top level.
    /// Keys whose feature is not built yet (planned for M9). Any value but
    /// the default is refused at startup, so that no setting is accepted
    /// and ignored.
    public static let notImplemented: Set<String> = [
        "page.dewarp",
    ]

    /// Keys of the next milestone (names from the content), accepted with
    /// their shipped defaults and marked by --show-config.
    public static let notBuilt: Set<String> = []

    public static let sections: [String] = {
        var seen: [String] = []
        for k in keys where !seen.contains(k.section) { seen.append(k.section) }
        return seen
    }()

    public static func keys(inSection section: String) -> [SettingKey] {
        keys.filter { $0.section == section }
    }

    /// The direct sub-tables of a section, such as `pdf` in `output`.
    static func subsections(of section: String) -> [String] {
        sections.compactMap { s in
            let prefix = section.isEmpty ? "" : section + "."
            guard s != section, s.hasPrefix(prefix) else { return nil }
            let rest = s.dropFirst(prefix.count)
            return rest.contains(".") ? nil : String(rest)
        }
    }
}

/// An invalid profile or option: names where it came from, the key, and the
/// allowed values.
public struct SettingsError: Error, CustomStringConvertible, Sendable {
    public struct Problem: Error, Sendable {
        public let message: String
        public let allowed: String?
    }

    /// The file, or the command-line option.
    public let origin: String
    public let key: String?
    public let problem: Problem

    public init(origin: String, key: String?, message: String, allowed: String? = nil) {
        self.origin = origin
        self.key = key
        self.problem = Problem(message: message, allowed: allowed)
    }

    public var description: String {
        var s = origin
        if let key { s += ": \(key)" }
        s += ": \(problem.message)"
        if let allowed = problem.allowed { s += ". Allowed: \(allowed)" }
        return s
    }
}

extension Schema {
    /// Flattens a parsed profile into dotted paths and validates every entry.
    /// Unknown tables and keys are errors.
    public static func validate(table: [String: TOMLValue], origin: String) throws(SettingsError) -> [String: TOMLValue] {
        var result: [String: TOMLValue] = [:]
        try walk(table, section: "", origin: origin, into: &result)
        return result
    }

    private static func walk(
        _ table: [String: TOMLValue], section: String, origin: String, into result: inout [String: TOMLValue]
    ) throws(SettingsError) {
        let subsections = subsections(of: section)
        for name in table.keys.sorted() {
            let value = table[name]!
            let path = section.isEmpty ? name : "\(section).\(name)"
            if subsections.contains(name) {
                guard case let .table(sub) = value else {
                    throw SettingsError(origin: origin, key: path, message: "expected a table [\(path)], got \(value.typeName)")
                }
                try walk(sub, section: path, origin: origin, into: &result)
                continue
            }
            guard let key = byPath[path] else {
                let names = keys(inSection: section).map(\.name) + subsections.map { "[\(section.isEmpty ? "" : section + ".")\($0)]" }
                let place = section.isEmpty ? "at the top level" : "in [\(section)]"
                throw SettingsError(origin: origin, key: path, message: "unknown key \(place)",
                                    allowed: names.joined(separator: ", "))
            }
            switch key.kind.validate(value) {
            case let .success(v): result[path] = v
            case let .failure(p):
                throw SettingsError(origin: origin, key: path, message: p.message, allowed: p.allowed)
            }
        }
    }

    /// Validates one value for a dotted path, as given on the command line.
    public static func validate(path: String, value: TOMLValue, origin: String) throws(SettingsError) -> TOMLValue {
        guard let key = byPath[path] else {
            let section = path.contains(".") ? String(path[..<path.lastIndex(of: ".")!]) : ""
            if section.isEmpty || !sections.contains(section) {
                let all = ["description"] + sections.filter { !$0.isEmpty }.map { "\($0).KEY" }
                throw SettingsError(origin: origin, key: path, message: "unknown key", allowed: all.joined(separator: ", "))
            }
            throw SettingsError(origin: origin, key: path, message: "unknown key in [\(section)]",
                                allowed: keys(inSection: section).map(\.path).joined(separator: ", "))
        }
        switch key.kind.validate(value) {
        case let .success(v): return v
        case let .failure(p): throw SettingsError(origin: origin, key: path, message: p.message, allowed: p.allowed)
        }
    }
}
