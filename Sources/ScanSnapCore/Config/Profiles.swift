// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// A profile file read and validated.
public struct Profile: Sendable {
    /// `default`, the `NAME` of `profiles/NAME.toml`, or a file's base name.
    public let name: String
    /// The file, or nil when no `default.toml` exists and only the built-in
    /// defaults apply.
    public let path: String?
    /// Validated values by dotted path.
    public let values: [String: TOMLValue]

    public init(name: String, path: String?, values: [String: TOMLValue]) {
        self.name = name
        self.path = path
        self.values = values
    }

    public var description: String? {
        if case let .string(s) = values["description"] { s } else { nil }
    }
}

/// Finds and reads profiles under the configuration directory
/// (`~/.config/scansnap` in normal use).
public struct ProfileStore: Sendable {
    public let configDirectory: URL
    /// The directory relative paths are resolved against.
    public let workingDirectory: URL
    /// The size names profiles may use: the built-in ones, and those of
    /// `sizes.toml` in a store from `loadingSizes()`.
    public let sizes: PaperSizes

    public init(configDirectory: URL, workingDirectory: URL, sizes: PaperSizes = .builtIn) {
        self.configDirectory = configDirectory
        self.workingDirectory = workingDirectory
        self.sizes = sizes
    }

    public var sizesURL: URL { PaperSizes.url(configDirectory: configDirectory) }

    /// This store with the sizes of `sizes.toml` in the configuration
    /// directory, if there is one. An error in the file is an error here.
    public func loadingSizes() throws(SettingsError) -> ProfileStore {
        ProfileStore(configDirectory: configDirectory, workingDirectory: workingDirectory,
                     sizes: try PaperSizes.load(sizesURL))
    }

    public static var defaultConfigDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/scansnap", directoryHint: .isDirectory)
    }

    public var defaultProfileURL: URL { configDirectory.appending(path: "default.toml") }
    public var profilesDirectory: URL { configDirectory.appending(path: "profiles", directoryHint: .isDirectory) }

    /// True when `--profile` names a file rather than a profile.
    public static func isPath(_ selector: String) -> Bool {
        selector.contains("/") || selector.hasSuffix(".toml")
    }

    /// Loads the profile selected by the last `--profile`, or the default.
    public func load(selector: String?) throws(SettingsError) -> Profile {
        guard let selector else {
            if FileManager.default.fileExists(atPath: defaultProfileURL.path) {
                return try read(url: defaultProfileURL, name: "default")
            }
            return Profile(name: "default", path: nil, values: [:])
        }
        if Self.isPath(selector) {
            let url = PathExpansion.url(for: selector, relativeTo: workingDirectory)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw SettingsError(origin: "--profile", key: nil, message: "no such file: \(url.path)")
            }
            return try read(url: url, name: url.deletingPathExtension().lastPathComponent)
        }
        let url = profilesDirectory.appending(path: "\(selector).toml")
        if FileManager.default.fileExists(atPath: url.path) {
            return try read(url: url, name: selector)
        }
        if selector == "default" {
            return try load(selector: nil)
        }
        let available = list().map(\.name)
        throw SettingsError(
            origin: "--profile", key: nil,
            message: "no profile \"\(selector)\" (looked for \(url.path))",
            allowed: available.isEmpty ? nil : available.joined(separator: ", ")
        )
    }

    /// Reads and validates one profile file.
    public func read(url: URL, name: String) throws(SettingsError) -> Profile {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw SettingsError(origin: url.path, key: nil, message: "cannot read the file: \(error.localizedDescription)")
        }
        let table: [String: TOMLValue]
        do {
            table = try TOMLReader.parse(text)
        } catch {
            throw SettingsError(origin: url.path, key: nil, message: "not valid TOML: \(error.message)")
        }
        let values = try Schema.validate(table: table, origin: url.path, sizes: sizes)
        return Profile(name: name, path: url.path, values: values)
    }

    public struct Listing: Sendable {
        public let name: String
        public let path: String?
        /// The description, or the reason the file could not be read.
        public let description: String
        public let isValid: Bool
    }

    /// The default profile and every file in `profiles/`, sorted by name.
    public func list() -> [Listing] {
        var result: [Listing] = []
        if FileManager.default.fileExists(atPath: defaultProfileURL.path) {
            result.append(listing(url: defaultProfileURL, name: "default"))
        } else {
            result.append(Listing(name: "default", path: nil, description: "(built-in defaults, no default.toml)", isValid: true))
        }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: profilesDirectory, includingPropertiesForKeys: nil
        )) ?? []
        for url in files.filter({ $0.pathExtension == "toml" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            result.append(listing(url: url, name: url.deletingPathExtension().lastPathComponent))
        }
        return result
    }

    private func listing(url: URL, name: String) -> Listing {
        do {
            let profile = try read(url: url, name: name)
            return Listing(name: name, path: url.path, description: profile.description ?? "", isValid: true)
        } catch {
            return Listing(name: name, path: url.path, description: "(invalid: \(error.description))", isValid: false)
        }
    }
}

public enum PathExpansion {
    /// Expands a leading `~` and resolves a relative path against `base`.
    public static func url(for path: String, relativeTo base: URL) -> URL {
        let expanded = expandTilde(path)
        if expanded.hasPrefix("/") {
            return URL(filePath: expanded).standardizedFileURL
        }
        return base.appending(path: expanded).standardizedFileURL
    }

    public static func expandTilde(_ path: String) -> String {
        if path == "~" { return FileManager.default.homeDirectoryForCurrentUser.path }
        if path.hasPrefix("~/") {
            return FileManager.default.homeDirectoryForCurrentUser.path + path.dropFirst(1)
        }
        return path
    }
}
