// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

/// The size names of sizes.toml, and where they are accepted.
@Suite struct SizesFile {
    static let file = """
    check = "6in x 2.75in"          # personal check
    photo-4x6 = "4in x 6in"
    a4 = "200mm x 290mm"            # replaces the built-in size
    """

    @Test func parsesNamesAndSizes() throws {
        let sizes = try PaperSizes.parse(Self.file)
        #expect(sizes.file.keys.sorted() == ["a4", "check", "photo-4x6"])
        let check = try #require(sizes.size(named: "check"))
        #expect(check.name == "check")
        #expect(abs(check.width.inches - 6) < 1e-9 && abs(check.height.inches - 2.75) < 1e-9)
        #expect(sizes.size(named: "letter") == PaperSize.named("letter"))
        #expect(sizes.size(named: "tabloid") == nil)
        #expect(try PaperSizes.parse("").file.isEmpty)
        #expect(try PaperSizes.parse("# only a comment\n").file.isEmpty)
    }

    @Test func aFileNameReplacesTheBuiltInSize() throws {
        let sizes = try PaperSizes.parse(Self.file)
        #expect(sizes.size(named: "a4") == PaperSize(name: "a4", width: Length(millimeters: 200), height: Length(millimeters: 290)))
        let entries = sizes.entries
        // The built-in names in their order, then the file's own, sorted.
        #expect(entries.map(\.name) == PaperSize.names + ["check", "photo-4x6"])
        #expect(entries.first { $0.name == "a4" }?.origin == .fileReplacingBuiltIn)
        #expect(entries.first { $0.name == "a4" }?.size.width.millimeters == 200)
        #expect(entries.first { $0.name == "letter" }?.origin == .builtIn)
        #expect(entries.first { $0.name == "check" }?.origin == .file)
        #expect(sizes.fileOnlyNames == ["check", "photo-4x6"])
    }

    /// The error of a sizes.toml with `text`, from a file at /x/sizes.toml.
    static func error(_ text: String) -> SettingsError? {
        do {
            _ = try PaperSizes.parse(text, file: "/x/sizes.toml")
            return nil
        } catch {
            return error
        }
    }

    @Test(arguments: [
        ("Check = \"6in x 2.75in\"", "Check", "lowercase letters, digits, and hyphens"),
        ("1check = \"6in x 2.75in\"", "1check", "beginning with a letter"),
        ("my_check = \"6in x 2.75in\"", "my_check", "invalid name"),
        ("auto = \"6in x 2.75in\"", "auto", "\"auto\" cannot be a size name"),
        ("big = \"letter\"", "big", "\"letter\" is a name, not a size"),
        ("big = \"check\"", "big", "\"check\" is a name, not a size"),
        ("wide = \"11in x 8.5in\"", "wide", "wider than the scanner's"), ("turned = \"11in x 8.5in\"", "turned", "; write it as \"8.5in x 11in\", since a sheet matches a size in either orientation"),
        ("long = \"8.5in x 20in\"", "long", "longer than the scanner's"),
        ("six = 6", "six", "expected a string \"WIDTH x HEIGHT\", got integer 6"),
        ("odd = \"6 by 3 in\"", "odd", "invalid size \"6 by 3 in\""),
        ("nested.one = \"4in x 6in\"", "nested", "expected a string"),
    ])
    func wrongLines(line: String, key: String, reason: String) throws {
        let e = try #require(Self.error("ok = \"4in x 6in\"\n" + line + "\n"), "accepted: \(line)")
        #expect(e.origin == "/x/sizes.toml")
        #expect(e.key == key)
        #expect(e.description.hasPrefix("/x/sizes.toml: \(key): "))
        #expect(e.description.contains(reason), "\(e)")
    }

    @Test func invalidTOMLNamesTheFile() throws {
        let e = try #require(Self.error("check = \"6in x 2.75in"))
        #expect(e.description.hasPrefix("/x/sizes.toml: not valid TOML"))
    }

    @Test func loadReadsTheFileOfTheConfigurationDirectory() throws {
        let fixture = try ConfigFixture()
        #expect(try fixture.store.loadingSizes().sizes == .builtIn)
        let other = try ConfigFixture(["sizes.toml": Self.file])
        let sizes = try other.store.loadingSizes().sizes
        #expect(sizes.file.count == 3)
        let broken = try ConfigFixture(["sizes.toml": "auto = \"4in x 6in\"\n"])
        let e = try #require(throws: SettingsError.self) { try broken.store.loadingSizes() }
        #expect(e.origin == broken.root.appending(path: "sizes.toml").path)
        #expect(e.key == "auto")
    }

    @Test func fileNamesWorkInPageSizeAndSnap() throws {
        let fixture = try ConfigFixture([
            "sizes.toml": Self.file,
            "profiles/p.toml": "[page]\nsize = \"check\"\nsnap = [\"photo-4x6\", \"a4\", \"letter\"]\n",
        ])
        let store = try fixture.store.loadingSizes()
        let profile = try store.load(selector: "p")
        let s = try ResolvedSettings.resolve(profile: profile, overrides: [], sizes: store.sizes).settings
        #expect(s.page.size == .fixed(store.sizes.size(named: "check")!))
        #expect(s.page.snap.map(\.name) == ["photo-4x6", "a4", "letter"])
        #expect(s.page.snap[1].width.millimeters == 200)
        // Without the file, the same profile is refused.
        #expect(throws: SettingsError.self) { try fixture.store.load(selector: "p") }
    }

    @Test func fileNamesWorkInSet() throws {
        let sizes = try PaperSizes.parse(Self.file)
        let size = try Override.parseSet("page.size=check", sizes: sizes)
        let snap = try Override.parseSet("page.snap=[\"photo-4x6\", \"letter\"]", sizes: sizes)
        let s = try ResolvedSettings.resolve(profile: Profile(name: "p", path: nil, values: [:]), overrides: [size, snap],
                                             sizes: sizes).settings
        #expect(s.page.size == .fixed(sizes.size(named: "check")!))
        #expect(s.page.snap.map(\.name) == ["photo-4x6", "letter"])
        #expect(throws: SettingsError.self) { try Override.parseSet("page.size=check") }
    }

    @Test func unknownNamesListBothKinds() throws {
        let sizes = try PaperSizes.parse(Self.file)
        let e = try #require(throws: SettingsError.self) {
            try Override.parseSet("page.size=tabloid", sizes: sizes)
        }
        #expect(e.problem.message == "unknown size name \"tabloid\"")
        let allowed = try #require(e.problem.allowed)
        #expect(allowed.contains("\"letter\", \"legal\", \"half-letter\""))
        #expect(allowed.contains("\"credit-card\", from sizes.toml: \"check\", \"photo-4x6\", or \"WIDTH x HEIGHT\""))
        let list = try #require(throws: SettingsError.self) {
            try Override.parseSet("page.snap=[\"tabloid\"]", sizes: sizes)
        }
        #expect(list.problem.allowed?.contains("\"credit-card\"; from sizes.toml: \"check\", \"photo-4x6\")") == true)
        // Without the file, only the built-in names.
        let builtIn = try #require(throws: SettingsError.self) { try Override.parseSet("page.size=tabloid") }
        #expect(builtIn.problem.allowed?.contains("sizes.toml") == false)
    }

    @Test func showConfigListsTheNames() throws {
        let sizes = try PaperSizes.parse(Self.file)
        let toml = try ResolvedSettings.resolve(profile: Profile(name: "p", path: nil, values: [:]), overrides: [], sizes: sizes)
            .renderTOML()
        let line = try #require(toml.split(separator: "\n").first { $0.hasPrefix("size = ") })
        #expect(line.contains("from sizes.toml: \"check\", \"photo-4x6\""))
    }

    /// Docs/examples/sizes.toml: every line valid, and its header names the
    /// built-in sizes and `--list-sizes`.
    @Test func theExampleFile() throws {
        let url = ExampleProfiles.repository.appending(path: "Docs/examples/sizes.toml")
        let sizes = try PaperSizes.load(url)
        #expect(sizes.file.count == 16)
        #expect(sizes.fileOnlyNames.count == 16, "the example replaces a built-in size")
        let text = try String(contentsOf: url, encoding: .utf8)
        let header = text.components(separatedBy: "\n").prefix { $0.hasPrefix("#") }.joined(separator: "\n")
        for name in PaperSize.names {
            #expect(header.contains(name), "the header does not name \(name)")
        }
        #expect(header.contains("--list-sizes"))
    }
}
