// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// A length from a profile, such as `"10mm"`, `"4in"`, or `"0"`.
public struct Length: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let millimeters: Double

    public init(millimeters: Double) { self.millimeters = millimeters }

    public static let units: [(suffix: String, millimeters: Double)] = [
        ("mm", 1), ("cm", 10), ("in", 25.4), ("pt", 25.4 / 72),
    ]

    /// Parses `NUMBER UNIT`, with optional space between, or a bare `0`.
    public init?(parsing text: String) {
        let s = text.trimmingCharacters(in: .whitespaces)
        if let zero = Double(s), zero == 0 {
            self.millimeters = 0
            return
        }
        for (suffix, factor) in Self.units where s.hasSuffix(suffix) {
            let number = s.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard !number.isEmpty, let value = Double(number), value.isFinite, value >= 0 else { return nil }
            self.millimeters = value * factor
            return
        }
        return nil
    }

    public var inches: Double { millimeters / 25.4 }

    /// Pixels at the given resolution.
    public func pixels(at dpi: Int) -> Double { inches * Double(dpi) }

    public var description: String {
        let rounded = (millimeters * 1000).rounded() / 1000
        return rounded == rounded.rounded() ? "\(Int(rounded))mm" : "\(rounded)mm"
    }
}

/// A time span from a profile, such as `"30d"`.
public struct TimeSpan: Equatable, Sendable {
    public let seconds: TimeInterval

    public static let units: [(suffix: String, seconds: TimeInterval)] = [
        ("h", 3600), ("d", 86400), ("w", 604_800),
    ]

    public init(seconds: TimeInterval) { self.seconds = seconds }

    public init?(parsing text: String) {
        let s = text.trimmingCharacters(in: .whitespaces)
        for (suffix, factor) in Self.units where s.hasSuffix(suffix) {
            let number = s.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard !number.isEmpty, let value = Double(number), value.isFinite, value >= 0 else { return nil }
            self.seconds = value * factor
            return
        }
        return nil
    }
}

/// A sheet size: one of the names, or a custom size.
public struct PaperSize: Equatable, Sendable, CustomStringConvertible {
    public let name: String?
    public let width: Length
    public let height: Length

    public init(name: String? = nil, width: Length, height: Length) {
        self.name = name
        self.width = width
        self.height = height
    }

    /// The built-in named sizes, upright, in millimeters. B5 and B6 are the
    /// JIS sizes, and postcard and business card the Japanese ones, as in
    /// ScanSnap Manager's list. The index cards are 3 x 5, 4 x 6, and
    /// 5 x 8 in, and the credit card is ISO/IEC 7810 ID-1.
    public static let named: [(String, Double, Double)] = [
        ("letter", 215.9, 279.4),
        ("legal", 215.9, 355.6),
        ("half-letter", 139.7, 215.9),
        ("a4", 210, 297),
        ("a5", 148, 210),
        ("a6", 105, 148),
        ("b5", 182, 257),
        ("b6", 128, 182),
        ("postcard", 100, 148),
        ("business-card", 55, 90),
        ("index-3x5", 76.2, 127),
        ("index-4x6", 101.6, 152.4),
        ("index-5x8", 127, 203.2),
        ("credit-card", 53.98, 85.6),
    ]

    public static var names: [String] { named.map(\.0) }

    /// The widest sheet the scanner reads (2592 pixels at 300 dpi).
    public static let maxWidth = Length(millimeters: 2592 / 300 * 25.4)
    /// The longest sheet the settings table allows (5324 lines at 300 dpi).
    public static let maxHeight = Length(millimeters: 5324 / 300 * 25.4)

    public static func named(_ name: String) -> PaperSize? {
        guard let entry = named.first(where: { $0.0 == name }) else { return nil }
        return PaperSize(name: entry.0, width: Length(millimeters: entry.1), height: Length(millimeters: entry.2))
    }

    /// Parses `"WIDTH x HEIGHT"` with lengths, for example `"100mm x 148mm"`.
    public init?(custom text: String) {
        let parts = text.lowercased().components(separatedBy: "x")
        guard parts.count == 2,
              let w = Length(parsing: parts[0]), let h = Length(parsing: parts[1]),
              w.millimeters > 0, h.millimeters > 0
        else { return nil }
        self.init(width: w, height: h)
    }

    public var description: String {
        name ?? "\(width) x \(height)"
    }
}
