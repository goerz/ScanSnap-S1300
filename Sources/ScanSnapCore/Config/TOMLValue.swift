// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import TOMLDecoder

/// A TOML value as a plain tree. Profiles are read into this form first, so
/// that validation sees every key the file contains, known or not.
public enum TOMLValue: Equatable, Sendable {
    case string(String)
    case integer(Int64)
    case float(Double)
    case bool(Bool)
    case array([TOMLValue])
    case table([String: TOMLValue])
    /// Dates and times are valid TOML, but no setting takes one.
    case dateTime(String)

    /// The TOML type name, for error messages.
    public var typeName: String {
        switch self {
        case .string: "string"
        case .integer: "integer"
        case .float: "float"
        case .bool: "boolean"
        case .array: "array"
        case .table: "table"
        case .dateTime: "date-time"
        }
    }

    /// The value written as TOML.
    public var tomlLiteral: String {
        switch self {
        case let .string(s): Self.quote(s)
        case let .integer(i): String(i)
        case let .float(d): Self.formatFloat(d)
        case let .bool(b): b ? "true" : "false"
        case let .array(items): "[" + items.map(\.tomlLiteral).joined(separator: ", ") + "]"
        case let .table(t):
            "{ " + t.keys.sorted().map { "\(Self.key($0)) = \(t[$0]!.tomlLiteral)" }
                .joined(separator: ", ") + " }"
        case let .dateTime(s): s
        }
    }

    static func formatFloat(_ d: Double) -> String {
        if d.isNaN { return "nan" }
        if d.isInfinite { return d > 0 ? "inf" : "-inf" }
        if d == d.rounded(), abs(d) < 1e15 { return String(format: "%.1f", d) }
        return "\(d)"
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7f {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// A key, bare if TOML allows it, quoted otherwise.
    static func key(_ k: String) -> String {
        let bare = !k.isEmpty && k.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "_" || $0 == "-"
        }
        return bare ? k : quote(k)
    }
}

/// A TOML document that could not be parsed.
public struct TOMLParseError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }
}

public enum TOMLReader {
    /// Parses a TOML document into a table.
    public static func parse(_ source: String) throws(TOMLParseError) -> [String: TOMLValue] {
        let table: TOMLTable
        do {
            table = try TOMLTable(source: source)
        } catch {
            throw TOMLParseError(message: error.description)
        }
        return convert(table)
    }

    /// Parses a single value written as TOML, such as `300`, `"gray"`, or
    /// `["en-US", "de-DE"]`.
    public static func parseValue(_ text: String) throws(TOMLParseError) -> TOMLValue {
        let table = try parse("v = \(text)\n")
        guard table.count == 1, let value = table["v"] else {
            throw TOMLParseError(message: "not a single TOML value")
        }
        return value
    }

    private static func convert(_ table: TOMLTable) -> [String: TOMLValue] {
        var result: [String: TOMLValue] = [:]
        for key in table.keys {
            if let t = try? table.table(forKey: key) {
                result[key] = .table(convert(t))
            } else if let a = try? table.array(forKey: key) {
                result[key] = .array(convert(a))
            } else if let s = try? table.string(forKey: key) {
                result[key] = .string(s)
            } else if let b = try? table.bool(forKey: key) {
                result[key] = .bool(b)
            } else if let i = try? table.integer(forKey: key) {
                result[key] = .integer(i)
            } else if let f = try? table.float(forKey: key) {
                result[key] = .float(f)
            } else if let d = try? table.offsetDateTime(forKey: key) {
                result[key] = .dateTime(d.description)
            } else if let d = try? table.localDateTime(forKey: key) {
                result[key] = .dateTime(d.description)
            } else if let d = try? table.localDate(forKey: key) {
                result[key] = .dateTime(d.description)
            } else if let d = try? table.localTime(forKey: key) {
                result[key] = .dateTime(d.description)
            }
        }
        return result
    }

    private static func convert(_ array: TOMLArray) -> [TOMLValue] {
        (0..<array.count).compactMap { i -> TOMLValue? in
            if let t = try? array.table(atIndex: i) { return .table(convert(t)) }
            if let a = try? array.array(atIndex: i) { return .array(convert(a)) }
            if let s = try? array.string(atIndex: i) { return .string(s) }
            if let b = try? array.bool(atIndex: i) { return .bool(b) }
            if let n = try? array.integer(atIndex: i) { return .integer(n) }
            if let f = try? array.float(atIndex: i) { return .float(f) }
            if let d = try? array.offsetDateTime(atIndex: i) { return .dateTime(d.description) }
            if let d = try? array.localDateTime(atIndex: i) { return .dateTime(d.description) }
            if let d = try? array.localDate(atIndex: i) { return .dateTime(d.description) }
            if let d = try? array.localTime(atIndex: i) { return .dateTime(d.description) }
            return nil
        }
    }
}
