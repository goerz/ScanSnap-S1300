// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// Where a resolved value came from, for `--show-config`.
public enum SettingSource: Equatable, Sendable, CustomStringConvertible {
    case builtIn
    case profile
    /// The option that set it, such as `--mono` or `--set`.
    case commandLine(String)
    /// Follows another key, as `page.rotate_back` follows `page.rotate`.
    case follows(String)

    public var description: String {
        switch self {
        case .builtIn: "built-in"
        case .profile: "profile"
        case let .commandLine(option): "command line, \(option)"
        case let .follows(path): "follows \(path)"
        }
    }
}

/// One command-line setting, applied in the order given.
public struct Override: Equatable, Sendable {
    public let path: String
    public let value: TOMLValue
    /// The option, for messages and `--show-config`.
    public let option: String

    public init(path: String, value: TOMLValue, option: String) {
        self.path = path
        self.value = value
        self.option = option
    }

    /// What `--raw` sets: everything in `[page]` and `[image]` off, except
    /// `image.mode`, `depth`, `binarize`, and `threshold`.
    public static let raw: [Override] = ([
        ("page.crop", .bool(false)), ("page.deskew", .string("off")), ("page.dewarp", .bool(false)),
        ("page.rotate", .integer(0)), ("page.rotate_back", .integer(0)), ("page.blank", .string("keep")),
        ("page.snap", .array([])), ("page.size", .string("auto")),
        ("image.background", .string("keep")), ("image.streaks", .bool(false)), ("image.dust", .bool(false)),
        ("image.bleed_through", .bool(false)), ("image.text_contrast", .bool(false)),
        ("image.despeckle", .integer(0)), ("image.edge_fill", .string("0")), ("image.gamma", .float(1.0)),
        ("image.brightness", .integer(0)),
    ] as [(String, TOMLValue)]).map { Override(path: $0.0, value: $0.1, option: "--raw") }

    /// Parses `SECTION.KEY=VALUE` from `--set`. The value is read as TOML,
    /// and as a bare string when it is not valid TOML. A size name may be
    /// one of `sizes`.
    public static func parseSet(_ argument: String, sizes: PaperSizes = .builtIn) throws(SettingsError) -> Override {
        guard let eq = argument.firstIndex(of: "=") else {
            throw SettingsError(origin: "--set \(argument)", key: nil, message: "expected SECTION.KEY=VALUE")
        }
        let path = argument[..<eq].trimmingCharacters(in: .whitespaces)
        let text = String(argument[argument.index(after: eq)...])
        let value = (try? TOMLReader.parseValue(text)) ?? .string(text)
        let validated = try Schema.validate(path: path, value: value, origin: "--set \(argument)", sizes: sizes)
        return Override(path: path, value: validated, option: "--set")
    }
}

/// The settings of one session: built-in defaults, then the profile, then the
/// command line.
public struct ResolvedSettings: Sendable {
    public struct Entry: Sendable {
        public let value: TOMLValue
        public let source: SettingSource
    }

    public let profile: Profile
    public let entries: [String: Entry]
    public let settings: Settings
    /// The size names the settings may use, for the allowed values.
    public let sizes: PaperSizes

    /// The settings of `profile` (validated with `sizes`) and `overrides`.
    public static func resolve(
        profile: Profile, overrides: [Override], sizes: PaperSizes = .builtIn
    ) throws(SettingsError) -> ResolvedSettings {
        var entries: [String: Entry] = [:]
        var follows: [String: String] = [:]
        for key in Schema.keys {
            switch key.defaultValue {
            case let .value(v): entries[key.path] = Entry(value: v, source: .builtIn)
            case let .follows(other): follows[key.path] = other
            }
        }
        for (path, value) in profile.values {
            entries[path] = Entry(value: value, source: .profile)
        }
        for o in overrides {
            let value = try Schema.validate(path: o.path, value: o.value, origin: o.option, sizes: sizes)
            entries[o.path] = Entry(value: value, source: .commandLine(o.option))
        }
        for (path, other) in follows where entries[path] == nil {
            entries[path] = Entry(value: entries[other]!.value, source: .follows(other))
        }
        for key in Schema.keys where Schema.notImplemented.contains(key.path) {
            guard case let .value(builtIn) = key.defaultValue, let entry = entries[key.path], entry.value != builtIn
            else { continue }
            let origin = switch entry.source {
            case let .commandLine(option): option
            default: profile.path ?? "profile \"\(profile.name)\""
            }
            throw SettingsError(origin: origin, key: key.path,
                                message: "is not implemented yet; only \(builtIn.tomlLiteral) is accepted")
        }
        let settings = Settings(values: entries.mapValues(\.value), profileName: profile.name, sizes: sizes)
        return ResolvedSettings(profile: profile, entries: entries, settings: settings, sizes: sizes)
    }

    public func value(_ path: String) -> TOMLValue { entries[path]!.value }

    /// The complete settings as TOML, each value annotated with its source.
    public func renderTOML() -> String {
        var lines: [String] = []
        if let path = profile.path {
            lines.append("# profile \"\(profile.name)\": \(path)")
        } else {
            lines.append("# profile \"\(profile.name)\": built-in defaults only")
        }
        lines.append("# Every key is explained in \(Schema.referencePage).")
        for section in Schema.sections {
            let keys = Schema.keys(inSection: section)
            if !section.isEmpty {
                lines.append("")
                lines.append("[\(section)]")
            }
            let rendered = keys.map { k in "\(TOMLValue.key(k.name)) = \(entries[k.path]!.value.tomlLiteral)" }
            let width = rendered.map(\.count).max() ?? 0
            for (k, text) in zip(keys, rendered) {
                let pad = String(repeating: " ", count: width - text.count)
                let allowed = switch k.path {
                case _ where Schema.notImplemented.contains(k.path): "Not implemented yet"
                case _ where Schema.notBuilt.contains(k.path): "Allowed: \(k.kind.allowed(sizes: sizes)). Not implemented yet"
                default: "Allowed: \(k.kind.allowed(sizes: sizes))"
                }
                if let summary = Schema.summaries[k.path] { lines.append("# " + summary) }
                lines.append("\(text)\(pad)  # \(entries[k.path]!.source). \(allowed)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
