// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

/// The example profiles in Docs/examples/profiles and their table in
/// Docs/configuration.md.
@Suite struct ExampleProfiles {
    static let repository = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let folder = "Docs/examples/profiles"
    static let heading = "### Example profiles"

    /// The base names of the example files, sorted.
    static func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(
            at: repository.appending(path: folder), includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "toml" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// Each example loaded as `--profile Docs/examples/profiles/NAME.toml`
    /// would load it from the repository's root, with a configuration
    /// directory without sizes.toml: an example uses only built-in size
    /// names, since a reader's sizes.toml may not have the others.
    static func load(_ name: String) throws -> Profile {
        let config = try ConfigFixture()
        let store = ProfileStore(configDirectory: config.root, workingDirectory: repository)
        return try store.load(selector: "\(folder)/\(name).toml")
    }

    struct Row {
        var name: String
        var link: String
        var keys: [String]
    }

    /// The rows of the table under the heading, up to the first line after
    /// it that is not part of the table.
    static func rows() throws -> [Row] {
        let text = try String(contentsOf: repository.appending(path: "Docs/configuration.md"), encoding: .utf8)
        let lines = text.components(separatedBy: "\n")
        let start = try #require(lines.firstIndex(of: heading), "no \"\(heading)\" in configuration.md")
        let table = lines[(start + 1)...].drop { !$0.hasPrefix("|") }.prefix { $0.hasPrefix("|") }
        var rows: [Row] = []
        for line in table.dropFirst(2) {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast()
                .map { $0.trimmingCharacters(in: .whitespaces) }
            try #require(cells.count == 3, "row with \(cells.count) cells: \(line)")
            let first = try #require(cells[0].firstMatch(of: /^\[`([^`]+)`\]\(([^)]+)\)$/), "first cell is not [`NAME`](PATH): \(cells[0])")
            let keys = cells[2].matches(of: /`([^`]+)`/).map { String($0.1) }
            rows.append(Row(name: String(first.1), link: String(first.2), keys: keys))
        }
        return rows
    }

    @Test func everyExampleLoadsAndResolves() throws {
        let names = try Self.names()
        #expect(!names.isEmpty)
        for name in names {
            do {
                let profile = try Self.load(name)
                #expect(profile.name == name)
                #expect(!(profile.description ?? "").isEmpty, "\(name) has no description for --list-profiles")
                _ = try ResolvedSettings.resolve(profile: profile, overrides: [])
            } catch {
                Issue.record("\(name).toml: \(error)")
            }
        }
    }

    @Test func tableMatchesTheFiles() throws {
        let names = try Self.names()
        let rows = try Self.rows()
        #expect(rows.map(\.name).sorted() == names, "rows and files differ")
        #expect(Set(rows.map(\.name)).count == rows.count, "a profile has two rows")
        for row in rows {
            #expect(row.link == "examples/profiles/\(row.name).toml", "\(row.name) links to \(row.link)")
            #expect(!row.keys.isEmpty, "\(row.name) names no keys")
            // A file that does not load fails everyExampleLoadsAndResolves.
            guard names.contains(row.name), let profile = try? Self.load(row.name) else { continue }
            for key in row.keys {
                #expect(profile.values[key] != nil, "\(row.name).toml does not set \(key)")
            }
        }
    }
}
