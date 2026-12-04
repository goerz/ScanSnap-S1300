// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The size names a profile and the command line may use: the built-in
/// ones, and those of `sizes.toml` in the configuration directory. A name
/// in the file that is also built in replaces the built-in size.
public struct PaperSizes: Equatable, Sendable {
    public static let fileName = "sizes.toml"

    /// Where a name comes from, for `--list-sizes`.
    public enum Origin: Equatable, Sendable, CustomStringConvertible {
        case builtIn
        case file
        /// The file gives a name that is also built in.
        case fileReplacingBuiltIn

        public var description: String {
            switch self {
            case .builtIn: "built in"
            case .file: PaperSizes.fileName
            case .fileReplacingBuiltIn: "\(PaperSizes.fileName), in place of the built-in size"
            }
        }
    }

    public struct Entry: Equatable, Sendable {
        public let name: String
        public let size: PaperSize
        public let origin: Origin
    }

    /// The sizes of the file by name.
    public let file: [String: PaperSize]

    public init(file: [String: PaperSize] = [:]) {
        self.file = file
    }

    /// Only the built-in names, as without a `sizes.toml`.
    public static let builtIn = PaperSizes()

    public static func url(configDirectory: URL) -> URL { configDirectory.appending(path: fileName) }

    /// The size of a name: from the file, else built in.
    public func size(named name: String) -> PaperSize? {
        file[name] ?? PaperSize.named(name)
    }

    /// A validated size, a name or a custom size, as a `PaperSize`.
    func resolve(_ text: String) -> PaperSize {
        size(named: text) ?? PaperSize(custom: text)!
    }

    /// The names of the file that are not built in, sorted.
    public var fileOnlyNames: [String] {
        file.keys.filter { PaperSize.named($0) == nil }.sorted()
    }

    /// Every name with its size: the built-in ones in their order, each
    /// with the file's size where the file replaces it, then the file's
    /// other names, sorted.
    public var entries: [Entry] {
        let builtIn = PaperSize.names.map { name in
            if let size = file[name] { Entry(name: name, size: size, origin: .fileReplacingBuiltIn) }
            else { Entry(name: name, size: PaperSize.named(name)!, origin: .builtIn) }
        }
        return builtIn + fileOnlyNames.map { Entry(name: $0, size: file[$0]!, origin: .file) }
    }

    /// The names, quoted, for the allowed values of a size: the built-in
    /// ones, then those only the file has.
    func quotedNames(fileSeparator: String) -> String {
        let quoted = { (names: [String]) in names.map { "\"\($0)\"" }.joined(separator: ", ") }
        let others = fileOnlyNames
        return quoted(PaperSize.names) + (others.isEmpty ? "" : "\(fileSeparator)from \(Self.fileName): \(quoted(others))")
    }

    /// Whether `text` has the form of a size name: lowercase letters,
    /// digits, and hyphens, beginning with a letter.
    public static func isName(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, ("a"..."z").contains(first) else { return false }
        return text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// What is wrong with a size name or a custom size, or nil. A sheet
    /// snaps to a `page.snap` size fed either way round (`eitherWay`), so
    /// there only its shorter side has to fit the scanner's width.
    func problem(_ text: String, eitherWay: Bool = false) -> String? {
        if size(named: text) != nil { return nil }
        guard let size = PaperSize(custom: text) else {
            return Self.isName(text) ? "unknown size name \"\(text)\"" : "invalid size \"\(text)\""
        }
        return Self.limitProblem(size, eitherWay: eitherWay)
    }

    /// Whether a custom size is beyond the scanner's width or length.
    static func limitProblem(_ size: PaperSize, eitherWay: Bool) -> String? {
        var size = size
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

    /// The sizes of `url`; only the built-in ones when there is no such
    /// file.
    public static func load(_ url: URL) throws(SettingsError) -> PaperSizes {
        guard FileManager.default.fileExists(atPath: url.path) else { return .builtIn }
        let source: String
        do {
            source = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw SettingsError(origin: url.path, key: nil, message: "cannot read the file: \(error.localizedDescription)")
        }
        return try parse(source, file: url.path)
    }

    /// Sizes from the text of a `sizes.toml`: one line `NAME = "WIDTH x
    /// HEIGHT"` per size. The size is upright as written, so its width has
    /// to fit the scanner as it would in `page.size`.
    public static func parse(_ source: String, file: String = fileName) throws(SettingsError) -> PaperSizes {
        let table: [String: TOMLValue]
        do {
            table = try TOMLReader.parse(source)
        } catch {
            throw SettingsError(origin: file, key: nil, message: "not valid TOML: \(error.message)")
        }
        var sizes: [String: PaperSize] = [:]
        for name in table.keys.sorted() {
            func fail(_ message: String) -> SettingsError { SettingsError(origin: file, key: name, message: message) }
            if name == "auto" {
                throw fail("\"auto\" cannot be a size name, since page.size = \"auto\" finds the size of each sheet")
            }
            guard isName(name) else {
                throw fail("invalid name; a name is lowercase letters, digits, and hyphens, beginning with a letter")
            }
            guard case let .string(text) = table[name]! else {
                throw fail("expected a string \"WIDTH x HEIGHT\", got \(table[name]!.typeName) \(table[name]!.tomlLiteral)")
            }
            guard let size = PaperSize(custom: text) else {
                if isName(text) {
                    throw fail("\"\(text)\" is a name, not a size; give \"WIDTH x HEIGHT\" such as \"100mm x 148mm\"")
                }
                throw fail("invalid size \"\(text)\"; give \"WIDTH x HEIGHT\" with mm, cm, in, or pt, such as \"100mm x 148mm\"")
            }
            if let why = limitProblem(size, eitherWay: false) {
                // A sheet matches a size in either orientation, so the
                // size can be written the way it fits.
                if limitProblem(size, eitherWay: true) == nil {
                    let parts = text.split(separator: "x").map { $0.trimmingCharacters(in: .whitespaces) }
                    let turned = parts.count == 2 ? "\(parts[1]) x \(parts[0])" : "\(size.height) x \(size.width)"
                    throw fail("\(why); write it as \"\(turned)\", since a sheet matches a size in either orientation")
                }
                throw fail(why)
            }
            sizes[name] = PaperSize(name: name, width: size.width, height: size.height)
        }
        return PaperSizes(file: sizes)
    }
}
