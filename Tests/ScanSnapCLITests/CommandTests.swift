// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore

final class Capture: TextSink, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    func write(_ s: String) { lock.withLock { buffer += s } }
    var text: String { lock.withLock { buffer } }
    var snapshot: String { text }
}

func emptyStore() throws -> ProfileStore {
    let root = FileManager.default.temporaryDirectory.appending(path: "scansnap-cli-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root.appending(path: "profiles"), withIntermediateDirectories: true)
    return ProfileStore(configDirectory: root, workingDirectory: root)
}

func settings(_ arguments: [String]) throws -> ResolvedSettings {
    let command = try ScanSnapCommand.parse(arguments)
    return try command.resolveSettings(store: emptyStore())
}

@Suite struct CommandLineOptions {
    @Test func dedicatedOptions() throws {
        let s = try settings([
            "--simplex", "-r", "600", "--gray", "--paper", "a4", "--rotate", "180", "--keep-blank",
            "--no-ocr", "--lang", "en-US,de-DE", "-f", "tiff", "-d", "~/Scans", "-n", "{scan_date}_{title}", "--open",
        ]).settings
        #expect(s.scan.sides == .front)
        #expect(s.scan.resolution == 600)
        #expect(s.image.mode == .gray)
        #expect(s.page.size == .fixed(PaperSize.named("a4")!))
        #expect(s.page.rotate == .degrees(180))
        #expect(s.page.blank == .keep)
        #expect(!s.ocr.enabled)
        #expect(s.ocr.languages == .tags(["en-US", "de-DE"]))
        #expect(s.output.format == .tiff)
        #expect(s.output.directory == "~/Scans")
        #expect(s.name.template.source == "{scan_date}_{title}")
        #expect(s.output.open)
    }

    @Test func lastFlagWins() throws {
        #expect(try settings(["--duplex", "--simplex"]).settings.scan.sides == .front)
        #expect(try settings(["--simplex", "--duplex"]).settings.scan.sides == .duplex)
        #expect(try settings(["--mono", "--auto-color"]).settings.image.mode == .auto)
        #expect(try settings(["--no-ocr", "--ocr"]).settings.ocr.enabled)
        #expect(try settings(["--drop-blank", "--keep-blank"]).settings.page.blank == .keep)
    }

    @Test func applicationOrder() throws {
        // --raw, then --set in order, then the dedicated options.
        #expect(try settings(["--keep-blank", "-s", "page.blank=drop"]).settings.page.blank == .keep)
        #expect(try settings(["-s", "scan.sides=back", "--duplex"]).settings.scan.sides == .duplex)
        #expect(try settings(["-s", "page.crop=true", "--raw"]).settings.page.crop)
        #expect(try settings(["--drop-blank", "--raw"]).settings.page.blank == .drop)
        #expect(try settings(["-s", "image.mode=gray", "-s", "image.mode=mono"]).settings.image.mode == .mono)
    }

    @Test func outputExtensionSelectsFormat() throws {
        let r = try settings(["taxes.jpg"])
        #expect(r.settings.output.format == .jpeg)
        #expect(r.entries["output.format"]!.source == .commandLine("OUTPUT"))
        #expect(try settings(["taxes.jpg", "-f", "pdf"]).settings.output.format == .pdf)
        #expect(try settings(["taxes"]).settings.output.format == .pdf)
        #expect(try settings(["-f", "jpg"]).settings.output.format == .jpeg)
    }

    @Test func badValuesAreUsageErrors() throws {
        #expect(throws: SettingsError.self) { try settings(["-r", "250"]) }
        #expect(throws: SettingsError.self) { try settings(["--rotate", "45"]) }
        #expect(throws: SettingsError.self) { try settings(["--paper", "tabloid"]) }
        #expect(throws: SettingsError.self) { try settings(["--lang", "english"]) }
        #expect(throws: SettingsError.self) { try settings(["-n", "{date}_{titel}"]) }
        #expect(throws: SettingsError.self) { try settings(["-f", "gif"]) }
        #expect(throws: SettingsError.self) { try settings(["-s", "scan.nope=1"]) }
    }

    @Test func lastProfileCounts() throws {
        let store = try emptyStore()
        try "[scan]\nresolution = 600\n".write(to: store.profilesDirectory.appending(path: "a.toml"), atomically: true, encoding: .utf8)
        try "[scan]\nresolution = 150\n".write(to: store.profilesDirectory.appending(path: "b.toml"), atomically: true, encoding: .utf8)
        let command = try ScanSnapCommand.parse(["-p", "a", "--profile", "b"])
        let r = try command.resolveSettings(store: store)
        #expect(r.settings.scan.resolution == 150)
        #expect(r.settings.profileName == "b")
    }

    @Test func showConfig() throws {
        let out = Capture()
        _ = try ScanSnapCommand.parse(["--show-config", "--mono"]).execute(store: emptyStore(), stdout: out)
        #expect(out.text.contains("mode = \"mono\""))
        #expect(out.text.contains("# command line, --mono"))
        #expect(out.text.hasPrefix("# profile \"default\": built-in defaults only"))
    }

    @Test func listProfiles() throws {
        let store = try emptyStore()
        try "description = \"Photo prints\"\n".write(to: store.profilesDirectory.appending(path: "photos.toml"), atomically: true, encoding: .utf8)
        try "bogus = 1\n".write(to: store.profilesDirectory.appending(path: "broken.toml"), atomically: true, encoding: .utf8)
        let out = Capture()
        _ = try ScanSnapCommand.parse(["--list-profiles"]).execute(store: store, stdout: out)
        let lines = out.text.split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines[0].hasPrefix("default"))
        #expect(lines[1].hasPrefix("broken") && lines[1].contains("invalid"))
        #expect(lines[2] == "photos   Photo prints")
    }

    @Test func conflictingModes() {
        #expect(throws: (any Error).self) { try ScanSnapCommand.parse(["--show-config", "--list-profiles"]) }
        #expect(throws: (any Error).self) { try ScanSnapCommand.parse(["--list-sizes", "--list-profiles"]) }
        #expect(throws: (any Error).self) { try ScanSnapCommand.parse(["--show-config", "--list-sizes"]) }
        #expect(throws: (any Error).self) { try ScanSnapCommand.parse(["--once", "--reprocess", "x"]) }
    }
}

@Suite struct ExitCodes {
    @Test func usageErrorsExitTwo() async throws {
        let config = try emptyStore().configDirectory
        #expect(await CLI.run(["--bogus"], configDirectory: config) == 2)
        #expect(await CLI.run(["--once", "--reprocess", "x"], configDirectory: config) == 2)
        let file = FileManager.default.temporaryDirectory.appending(path: "scansnap-\(UUID().uuidString).toml")
        try "[scan]\nresolution = 400\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(await CLI.run(["--profile", file.path, "--show-config"], configDirectory: config) == 2)
        try "[scan]\nresolution = 600\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(await CLI.run(["--profile", file.path, "-r", "250", "--show-config"], configDirectory: config) == 2)
        #expect(await CLI.run(["--profile", "/nonexistent/x.toml", "--show-config"], configDirectory: config) == 2)
    }

    @Test func aWrongSizesFileExitsTwoAtEveryStart() async throws {
        let store = try emptyStore()
        #expect(await CLI.run(["--show-config"], configDirectory: store.configDirectory) == 0)
        try "Check = \"6in x 2.75in\"\n".write(to: store.sizesURL, atomically: true, encoding: .utf8)
        for arguments in [["--show-config"], ["--list-profiles"], ["--list-sizes"], ["--paper", "a4", "--show-config"]] {
            #expect(await CLI.run(arguments, configDirectory: store.configDirectory) == 2, "\(arguments)")
        }
    }
}

/// sizes.toml on the command line, with a configuration directory of the
/// test's own.
@Suite struct SizeNames {
    static func store(_ sizes: String) throws -> ProfileStore {
        let store = try emptyStore()
        try sizes.write(to: store.sizesURL, atomically: true, encoding: .utf8)
        return store
    }

    static let file = "check = \"6in x 2.75in\"\nphoto-4x6 = \"4in x 6in\"\na4 = \"200mm x 290mm\"\n"

    @Test func paperAndSetTakeFileNames() throws {
        let store = try Self.store(Self.file)
        let resolved = try #require(try ScanSnapCommand.parse(["--paper", "check", "-s", "page.snap=[\"photo-4x6\", \"a4\"]"])
            .execute(store: store, stdout: Capture()))
        let check = PaperSize(name: "check", width: Length(parsing: "6in")!, height: Length(parsing: "2.75in")!)
        #expect(resolved.settings.page.size == .fixed(check))
        #expect(resolved.settings.page.snap.map(\.name) == ["photo-4x6", "a4"])
        #expect(resolved.settings.page.snap[1].height.millimeters == 290)
        let set = try #require(try ScanSnapCommand.parse(["-s", "page.size=photo-4x6"]).execute(store: store, stdout: Capture()))
        #expect(set.settings.page.size == .fixed(PaperSize(name: "photo-4x6", width: Length(parsing: "4in")!,
                                                           height: Length(parsing: "6in")!)))
    }

    @Test func profilesTakeFileNames() throws {
        let store = try Self.store(Self.file)
        try "[page]\nsize = \"check\"\nsnap = [\"photo-4x6\"]\n"
            .write(to: store.profilesDirectory.appending(path: "checks.toml"), atomically: true, encoding: .utf8)
        let resolved = try #require(try ScanSnapCommand.parse(["-p", "checks"]).execute(store: store, stdout: Capture()))
        #expect(resolved.settings.page.size == .fixed(try #require(try store.loadingSizes().sizes.size(named: "check"))))
        let out = Capture()
        _ = try ScanSnapCommand.parse(["--list-profiles"]).execute(store: store, stdout: out)
        #expect(!out.text.contains("invalid"), "\(out.text)")
    }

    @Test func unknownNameListsBothKinds() throws {
        let store = try Self.store(Self.file)
        let e = try #require(throws: SettingsError.self) {
            try ScanSnapCommand.parse(["--paper", "tabloid"]).execute(store: store, stdout: Capture())
        }
        #expect(e.description.contains("unknown size name \"tabloid\""))
        #expect(e.description.contains("\"letter\""))
        #expect(e.description.contains("from sizes.toml: \"check\", \"photo-4x6\""))
    }

    @Test func listSizes() throws {
        let out = Capture()
        _ = try ScanSnapCommand.parse(["--list-sizes"]).execute(store: Self.store(Self.file), stdout: out)
        let lines = out.text.split(separator: "\n").map(String.init)
        #expect(lines.count == PaperSize.names.count + 2)
        #expect(lines.first == "letter         8.5 x 11 in        215.9 x 279.4 mm  built in")
        #expect(lines.contains("a4             7.874 x 11.417 in  200 x 290 mm      sizes.toml, in place of the built-in size"))
        #expect(lines.contains("credit-card    2.125 x 3.37 in    53.98 x 85.6 mm   built in"))
        #expect(lines.suffix(2) == [
            "check          6 x 2.75 in        152.4 x 69.85 mm  sizes.toml",
            "photo-4x6      4 x 6 in           101.6 x 152.4 mm  sizes.toml",
        ])
        let plain = Capture()
        _ = try ScanSnapCommand.parse(["--list-sizes"]).execute(store: emptyStore(), stdout: plain)
        #expect(plain.text.split(separator: "\n").count == PaperSize.names.count)
        #expect(!plain.text.contains("sizes.toml"))
    }

    @Test func showConfigEndsWithTheCount() throws {
        let out = Capture()
        _ = try ScanSnapCommand.parse(["--show-config"]).execute(store: Self.store(Self.file), stdout: out)
        #expect(out.text.hasSuffix("\n# sizes.toml: 3 sizes, 1 in place of a built-in size\n"))
        #expect(out.text.contains("from sizes.toml: \"check\", \"photo-4x6\""))
        let one = Capture()
        _ = try ScanSnapCommand.parse(["--show-config"]).execute(store: Self.store("check = \"6in x 2.75in\"\n"), stdout: one)
        #expect(one.text.hasSuffix("\n# sizes.toml: 1 size\n"))
        let none = Capture()
        _ = try ScanSnapCommand.parse(["--show-config"]).execute(store: emptyStore(), stdout: none)
        #expect(none.text.hasSuffix("\n# sizes.toml: no sizes\n"))
    }
}
