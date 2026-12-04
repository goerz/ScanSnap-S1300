// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

/// Keeps Docs/configuration.md in step with the schema: every key has an
/// entry with its default, and the page names no key that does not exist.
@Suite struct ConfigurationReference {
    static let page: String = {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return (try? String(contentsOf: root.appending(path: Schema.referencePage), encoding: .utf8)) ?? ""
    }()

    /// The documented keys and the text of the line after each heading.
    static var entries: [(key: String, defaultLine: String)] {
        let lines = page.components(separatedBy: "\n")
        var result: [(String, String)] = []
        for (index, line) in lines.enumerated() {
            guard let match = line.wholeMatch(of: /### `([a-z_.]+)`/) else { continue }
            let next = lines[(index + 1)...].first { !$0.isEmpty } ?? ""
            result.append((String(match.1), next))
        }
        return result
    }

    @Test func everyKeyIsDocumentedOnceWithItsDefault() {
        #expect(!Self.page.isEmpty)
        let documented = Self.entries.map(\.key)
        let keys = Schema.keys.map(\.path)
        #expect(Set(documented) == Set(keys), "missing: \(Set(keys).subtracting(documented)), unknown: \(Set(documented).subtracting(keys))")
        #expect(documented.count == Set(documented).count)
        for key in Schema.keys {
            guard let line = Self.entries.first(where: { $0.key == key.path })?.defaultLine else { continue }
            let expected = switch key.defaultValue {
            case let .value(value): "Default: `\(value.tomlLiteral)`."
            case let .follows(other): "Default: the value of `\(other)`."
            }
            #expect(line.hasPrefix(expected), "\(key.path): \(line)")
        }
    }

    @Test func everyKeyHasASummary() {
        #expect(Set(Schema.summaries.keys) == Set(Schema.keys.map(\.path)))
        let rendered = (try? ResolvedSettings.resolve(profile: Profile(name: "p", path: nil, values: [:]), overrides: []))?
            .renderTOML() ?? ""
        #expect(rendered.contains("# " + Schema.summaries["scan.sides"]!))
        #expect(rendered.contains(Schema.referencePage))
    }

    /// The example profile at the end of the page is valid (the files in
    /// Docs/examples are tested by ExampleProfilesTests).
    @Test func theExampleProfilesResolve() throws {
        let examples = Self.page.components(separatedBy: "## A complete example").last ?? ""
        let blocks = examples.matches(of: /```toml\n([\s\S]*?)```/).map { String($0.1) }
        #expect(blocks.count == 1)
        for block in blocks {
            let fixture = try ConfigFixture(["profiles/example.toml": block])
            #expect(throws: Never.self) { _ = try fixture.store.load(selector: "example") }
        }
    }
}
