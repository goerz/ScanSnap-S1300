// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

/// A temporary configuration directory with the given files.
struct ConfigFixture {
    let root: URL

    init(_ files: [String: String] = [:]) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "scansnap-test-\(UUID().uuidString)")
        for (path, text) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    var store: ProfileStore { ProfileStore(configDirectory: root, workingDirectory: root) }
}

// Three example profiles: a default, an archive profile, and a photo profile.
let defaultExample = """
description = "Letters and bills: searchable PDF, named from content"

[scan]
resolution = 300

[output]
directory = "~/Pictures/ScanSnap"

[name]
template = "{date}_{title}"
"""

let photosExample = """
description = "Photo prints: 600 dpi color JPEG, paper tone kept"

[scan]
sides = "front"
resolution = 600

[page]
snap = []
rotate = 0

[image]
mode = "color"
background = "keep"
dust = true

[ocr]
enabled = false

[output]
format = "jpeg"

[output.jpeg]
quality = 95

[name]
template = "photo_{scan_date}_{n}"
extract = false
"""

let receiptsExample = """
description = "Receipts: grayscale, long narrow paper"

[scan]
sides = "front"
multifeed = "off"

[page]
snap = []

[image]
mode = "gray"

[output]
directory = "~/Pictures/ScanSnap"

[name]
template = "{date}_Receipt_{sender}"
"""

@Suite struct SpecExamples {
    let fixture: ConfigFixture

    init() throws {
        fixture = try ConfigFixture([
            "default.toml": defaultExample,
            "profiles/photos.toml": photosExample,
            "profiles/receipts.toml": receiptsExample,
        ])
    }

    @Test func defaultProfile() throws {
        let profile = try fixture.store.load(selector: nil)
        #expect(profile.name == "default")
        let s = try ResolvedSettings.resolve(profile: profile, overrides: []).settings
        #expect(s.description == "Letters and bills: searchable PDF, named from content")
        #expect(s.scan.resolution == 300)
        #expect(s.output.directory == "~/Pictures/ScanSnap")
        #expect(s.name.template.fields == [.date, .title])
        #expect(s.output.format == .pdf)
        #expect(s.profileName == "default")
    }

    @Test func photosProfile() throws {
        let profile = try fixture.store.load(selector: "photos")
        let r = try ResolvedSettings.resolve(profile: profile, overrides: [])
        let s = r.settings
        #expect(s.image.dust)
        #expect(s.scan.sides == .front)
        #expect(s.scan.resolution == 600)
        #expect(s.page.snap.isEmpty)
        #expect(s.page.rotate == .degrees(0))
        #expect(s.page.rotateBack == .degrees(0))
        #expect(r.entries["page.rotate_back"]!.source == .follows("page.rotate"))
        #expect(s.image.mode == .color)
        #expect(s.image.background == .keep)
        #expect(!s.ocr.enabled)
        #expect(s.output.format == .jpeg)
        #expect(s.output.jpegQuality == 95)
        #expect(s.name.template.source == "photo_{scan_date}_{n}")
        #expect(!s.name.extract)
        // Profiles stand alone: photos does not inherit default.toml's directory.
        #expect(s.output.directory == ".")
        #expect(r.entries["output.directory"]!.source == .builtIn)
        #expect(s.profileName == "photos")
    }

    @Test func receiptsProfile() throws {
        let profile = try fixture.store.load(selector: "receipts")
        let s = try ResolvedSettings.resolve(profile: profile, overrides: []).settings
        #expect(s.scan.sides == .front)
        #expect(s.scan.multifeed == .off)
        #expect(s.page.snap.isEmpty)
        #expect(s.image.mode == .gray)
        #expect(s.output.directory == "~/Pictures/ScanSnap")
        #expect(s.name.template.fields == [.date, .sender])
        #expect(s.scan.resolution == 300)
    }

    @Test func listing() {
        let names = fixture.store.list().map(\.name)
        #expect(names == ["default", "photos", "receipts"])
        #expect(fixture.store.list()[1].description == "Photo prints: 600 dpi color JPEG, paper tone kept")
    }

    @Test func profileByPath() throws {
        let profile = try fixture.store.load(selector: "profiles/photos.toml")
        #expect(profile.name == "photos")
        #expect(profile.values["scan.resolution"] == .integer(600))
    }

    @Test func missingProfile() {
        #expect(throws: SettingsError.self) { try fixture.store.load(selector: "nonexistent") }
    }
}

@Suite struct Precedence {
    @Test func builtInWhenNoDefaultFile() throws {
        let fixture = try ConfigFixture()
        let profile = try fixture.store.load(selector: nil)
        #expect(profile.path == nil)
        let r = try ResolvedSettings.resolve(profile: profile, overrides: [])
        #expect(r.settings.scan.resolution == 300)
        #expect(r.settings.page.snap.map(\.name) == ["letter", "legal", "a4", "a5"])
        #expect(r.entries.values.allSatisfy { $0.source == .builtIn || $0.source == .follows("page.rotate") })
    }

    @Test func profileOverridesBuiltIn() throws {
        let profile = Profile(name: "p", path: "/p.toml", values: ["scan.resolution": .integer(600)])
        let r = try ResolvedSettings.resolve(profile: profile, overrides: [])
        #expect(r.settings.scan.resolution == 600)
        #expect(r.entries["scan.resolution"]!.source == .profile)
    }

    @Test func commandLineOverridesProfile() throws {
        let profile = Profile(name: "p", path: "/p.toml", values: ["scan.resolution": .integer(600)])
        let r = try ResolvedSettings.resolve(
            profile: profile,
            overrides: [Override(path: "scan.resolution", value: .integer(150), option: "--resolution")]
        )
        #expect(r.settings.scan.resolution == 150)
        #expect(r.entries["scan.resolution"]!.source == .commandLine("--resolution"))
    }

    @Test func laterOverrideWins() throws {
        let r = try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: [
            try Override.parseSet("image.mode=gray"),
            Override(path: "image.mode", value: .string("mono"), option: "--mono"),
        ])
        #expect(r.settings.image.mode == .mono)
    }

    @Test func rotateBackFollowsUnlessSet() throws {
        let set = Profile(name: "p", path: "/p.toml", values: ["page.rotate_back": .integer(180)])
        let r1 = try ResolvedSettings.resolve(profile: set, overrides: [
            Override(path: "page.rotate", value: .integer(90), option: "--rotate"),
        ])
        #expect(r1.settings.page.rotate == .degrees(90))
        #expect(r1.settings.page.rotateBack == .degrees(180))
        let r2 = try ResolvedSettings.resolve(profile: Profile(name: "p", path: nil, values: [:]), overrides: [
            Override(path: "page.rotate", value: .integer(90), option: "--rotate"),
        ])
        #expect(r2.settings.page.rotateBack == .degrees(90))
    }

    @Test func rawLeavesModeAlone() throws {
        let profile = Profile(name: "p", path: "/p.toml", values: [
            "image.mode": .string("mono"), "image.threshold": .integer(140), "page.crop": .bool(true),
        ])
        let s = try ResolvedSettings.resolve(profile: profile, overrides: Override.raw).settings
        #expect(s.image.mode == .mono)
        #expect(s.image.threshold == 140)
        #expect(!s.page.crop)
        #expect(s.page.deskew == .off)
        #expect(!s.page.dewarp)
        #expect(s.page.rotate == .degrees(0) && s.page.rotateBack == .degrees(0))
        #expect(s.page.blank == .keep)
        #expect(s.page.snap.isEmpty)
        #expect(s.image.background == .keep)
        #expect(!s.image.streaks)
        #expect(s.image.despeckle == 0)
        #expect(s.image.edgeFill.millimeters == 0)
    }

    @Test func showConfigAnnotatesSources() throws {
        let profile = Profile(name: "p", path: "/x/p.toml", values: ["scan.sides": .string("front")])
        let r = try ResolvedSettings.resolve(profile: profile, overrides: [
            Override(path: "image.mode", value: .string("gray"), option: "--gray"),
        ])
        let text = r.renderTOML()
        #expect(text.contains("sides = \"front\""))
        #expect(text.contains("# profile. Allowed: \"duplex\", \"front\", \"back\"\n"))
        #expect(text.contains("# command line, --gray. Allowed:"))
        #expect(text.contains("# built-in. Allowed: 150, 200, 300, 600\n"))
        #expect(text.contains("[output.pdf]"))
        // The output is itself a valid profile.
        let reparsed = try TOMLReader.parse(text)
        let values = try Schema.validate(table: reparsed, origin: "show-config")
        #expect(values.count == Schema.keys.count)
    }

    @Test func unbuiltKeysAcceptOnlyTheirDefault() throws {
        let fromLine = try #require(throws: SettingsError.self) {
            try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: [
                Override(path: "page.dewarp", value: .bool(true), option: "--set"),
            ])
        }
        #expect(fromLine.origin == "--set" && fromLine.key == "page.dewarp")
        #expect(fromLine.problem.message.contains("not implemented yet"))
        let fromProfile = try #require(throws: SettingsError.self) {
            try ResolvedSettings.resolve(profile: Profile(name: "p", path: "/x/p.toml", values: ["page.dewarp": .bool(true)]),
                                         overrides: [])
        }
        #expect(fromProfile.origin == "/x/p.toml" && fromProfile.key == "page.dewarp")
        #expect(throws: SettingsError.self) {
            try ResolvedSettings.resolve(profile: Profile(name: "p", path: nil, values: ["page.dewarp": .bool(true)]),
                                         overrides: [])
        }
        // The default, stated, is fine, and --show-config marks the key.
        let r = try ResolvedSettings.resolve(profile: Profile(name: "p", path: nil, values: ["page.dewarp": .bool(false)]),
                                             overrides: [])
        let text = r.renderTOML()
        for key in ["dewarp = false"] {
            #expect(text.split(separator: "\n").first { $0.hasPrefix(key) }?.hasSuffix("Not implemented yet") == true)
        }
    }
}

@Suite struct Validation {
    func load(_ text: String) throws(SettingsError) -> Profile {
        let fixture = try! ConfigFixture(["profiles/t.toml": text])
        return try fixture.store.load(selector: "t")
    }

    func error(_ text: String) -> SettingsError? {
        do {
            _ = try load(text)
            return nil
        } catch {
            return error
        }
    }

    @Test func unknownTopLevelKey() throws {
        let e = try #require(error("descripton = \"x\""))
        #expect(e.key == "descripton")
        #expect(e.origin.hasSuffix("profiles/t.toml"))
        #expect(e.description.contains("unknown key"))
        #expect(e.problem.allowed!.contains("description"))
    }

    @Test func unknownKeyInSection() throws {
        let e = try #require(error("[scan]\nresolutoin = 300"))
        #expect(e.key == "scan.resolutoin")
        #expect(e.problem.allowed!.contains("resolution"))
    }

    @Test func unknownSection() throws {
        let e = try #require(error("[scna]\nresolution = 300"))
        #expect(e.key == "scna")
    }

    @Test func unknownSubsection() throws {
        let e = try #require(error("[output.gif]\nquality = 3"))
        #expect(e.key == "output.gif")
        #expect(e.problem.allowed!.contains("[output.pdf]"))
    }

    @Test func sectionThatIsNotATable() throws {
        let e = try #require(error("scan = 3"))
        #expect(e.key == "scan")
    }

    @Test func wrongType() throws {
        let e = try #require(error("[scan]\nresolution = \"300\""))
        #expect(e.description.contains("expected an integer"))
        #expect(e.problem.allowed == "150, 200, 300, 600")
    }

    @Test func outsideAllowedSet() throws {
        let e = try #require(error("[scan]\nsides = \"both\""))
        #expect(e.problem.allowed == "\"duplex\", \"front\", \"back\"")
        #expect(error("[scan]\nresolution = 400") != nil)
        #expect(error("[image]\nthreshold = 256") != nil)
        #expect(error("[image]\nbrightness = -6") != nil)
        #expect(error("[image]\ndepth = 16") != nil)
        #expect(error("[output.pdf]\nquality = 0") != nil)
        #expect(error("[page]\nblank_threshold = 1.5") != nil)
        #expect(error("[page]\nrotate = 45") != nil)
        #expect(error("[page]\nrotate = \"90\"") != nil)
        #expect(error("[ocr]\npages = 0") != nil)
        #expect(error("[ocr]\npages = \"last\"") != nil)
        #expect(error("[ocr]\nlanguages = []") != nil)
        #expect(error("[ocr]\nlanguages = [\"english\"]") != nil)
        #expect(error("[output]\nkeep_raw = \"30 days\"") != nil)
        #expect(error("[output]\nformat = \"jpg\"") != nil)
        #expect(error("[name]\nseparator = \"/\"") != nil)
    }

    @Test func goodValues() throws {
        let p = try load("""
        [page]
        size = "100mm x 148mm"
        snap = ["a4", "business-card"]
        snap_tolerance = "0.25in"
        blank_threshold = 0
        rotate = "auto"
        rotate_back = 180
        [image]
        edge_fill = 0
        gamma = 2
        [ocr]
        languages = ["en-US", "de-DE", "zh-Hans"]
        pages = 2
        [output]
        keep_raw = "never"
        """)
        let s = try ResolvedSettings.resolve(profile: p, overrides: []).settings
        #expect(s.page.size == .fixed(PaperSize(width: Length(millimeters: 100), height: Length(millimeters: 148))))
        #expect(abs(s.page.snapTolerance.millimeters - 6.35) < 1e-9)
        #expect(s.page.blankThreshold == 0)
        #expect(s.page.rotateBack == .degrees(180))
        #expect(s.image.edgeFill.millimeters == 0)
        #expect(s.image.gamma == 2.0)
        #expect(s.ocr.languages == .tags(["en-US", "de-DE", "zh-Hans"]))
        #expect(s.ocr.pages == .count(2))
        #expect(s.output.keepRaw == .never)
    }

    @Test func lengthsAndDurations() {
        #expect(Length(parsing: "10mm")?.millimeters == 10)
        #expect(Length(parsing: "1.5cm")?.millimeters == 15)
        #expect(Length(parsing: "4in")?.millimeters == 101.6)
        #expect(Length(parsing: "72pt")?.millimeters == 25.4)
        #expect(Length(parsing: "0")?.millimeters == 0)
        #expect(Length(parsing: "10") == nil)
        #expect(Length(parsing: "mm") == nil)
        #expect(Length(parsing: "-1mm") == nil)
        #expect(TimeSpan(parsing: "30d") == TimeSpan(seconds: 2_592_000))
        #expect(TimeSpan(parsing: "12h") == TimeSpan(seconds: 43_200))
        #expect(TimeSpan(parsing: "2w") == TimeSpan(seconds: 1_209_600))
        #expect(TimeSpan(parsing: "30") == nil)
        #expect(TimeSpan(parsing: "30m") == nil)
    }

    @Test func paperSizeLimits() throws {
        #expect(error("[page]\nsize = \"230mm x 297mm\"") != nil)
        #expect(error("[page]\nsize = \"8.5in x 20in\"") != nil)
        #expect(error("[page]\nsize = \"8.5in x 14in\"") == nil)
        #expect(error("[page]\nsize = \"tabloid\"") != nil)
        // Snap sizes may be custom, and either way round.
        #expect(error("[page]\nsnap = [\"letter\", \"6in x 2.75in\", \"11in x 8.5in\"]") == nil)
        #expect(error("[page]\nsnap = [\"11in x 17in\"]") != nil)
        #expect(error("[page]\nsnap = [\"tabloid\"]") != nil)
    }

    @Test func builtInSizesAreUpright() throws {
        let inches: [(String, Double, Double)] = [
            ("half-letter", 5.5, 8.5), ("index-3x5", 3, 5), ("index-4x6", 4, 6), ("index-5x8", 5, 8),
        ]
        for (name, width, height) in inches {
            let size = try #require(PaperSize.named(name))
            #expect(abs(size.width.inches - width) < 1e-9 && abs(size.height.inches - height) < 1e-9, "\(name)")
        }
        #expect(PaperSize.named("credit-card") == PaperSize(name: "credit-card", width: Length(millimeters: 53.98),
                                                            height: Length(millimeters: 85.6)))
        for (name, width, height) in PaperSize.named {
            #expect(width <= height, "\(name) is not upright")
        }
        #expect(error("[page]\nsize = \"half-letter\"\nsnap = [\"index-3x5\", \"index-4x6\", \"index-5x8\", \"credit-card\"]") == nil)
    }

    @Test func templates() throws {
        #expect(error("[name]\ntemplate = \"{date}_{titel}\"") != nil)
        #expect(error("[name]\ntemplate = \"{date\"") != nil)
        #expect(error("[name]\ntemplate = \"date}\"") != nil)
        #expect(error("[name]\ntemplate = \"a/{date}\"") != nil)
        #expect(error("[name]\ntemplate = \"{date}-{sender}-{kind}-{pages}-{profile}-{n}\"") == nil)
        // The fallback must not depend on the document.
        let e = try #require(error("[name]\nfallback = \"{scan_date}_{title}\""))
        #expect(e.description.contains("{title}"))
        #expect(error("[name]\nfallback = \"{date}_{pages}_{n}\"") == nil)
    }

    @Test func invalidTOML() throws {
        let e = try #require(error("[scan\nresolution = 300"))
        #expect(e.description.contains("not valid TOML"))
        #expect(error("[scan]\nresolution = 300\nresolution = 600") != nil)
    }

    @Test func dateValueRejected() throws {
        #expect(error("description = 2026-12-03") != nil)
    }
}

@Suite struct SetOption {
    @Test func parsesTOML() throws {
        #expect(try Override.parseSet("scan.resolution=600").value == .integer(600))
        #expect(try Override.parseSet("ocr.languages=[\"en-US\"]").value == .array([.string("en-US")]))
        #expect(try Override.parseSet("image.bleed_through=true").value == .bool(true))
        #expect(try Override.parseSet("image.mode=\"gray\"").value == .string("gray"))
        #expect(try Override.parseSet("image.gamma=2").value == .float(2))
    }

    @Test func bareStringFallback() throws {
        #expect(try Override.parseSet("output.format=pdf").value == .string("pdf"))
        #expect(try Override.parseSet("name.template={date}_{title}").value == .string("{date}_{title}"))
        #expect(try Override.parseSet("output.directory=~/Pictures/Scans").value == .string("~/Pictures/Scans"))
    }

    @Test func fallbackStillValidated() {
        #expect(throws: SettingsError.self) { try Override.parseSet("output.format=gif") }
        #expect(throws: SettingsError.self) { try Override.parseSet("scan.resolution=high") }
    }

    @Test func malformed() {
        #expect(throws: SettingsError.self) { try Override.parseSet("scan.resolution") }
        #expect(throws: SettingsError.self) { try Override.parseSet("resolution=300") }
        #expect(throws: SettingsError.self) { try Override.parseSet("scan.nope=1") }
    }
}

@Suite struct OutputNames {
    let dir = URL(filePath: "/out", directoryHint: .isDirectory)
    let cwd = URL(filePath: "/cwd", directoryHint: .isDirectory)

    @Test func bareNameGoesToDirectory() {
        let t = OutputName.resolve("letter", bareNameDirectory: dir, workingDirectory: cwd, format: .pdf)
        #expect(t.url.path == "/out/letter.pdf")
        #expect(t.format == .pdf)
    }

    @Test func pathIsRelativeToWorkingDirectory() {
        let t = OutputName.resolve("sub/letter.pdf", bareNameDirectory: dir, workingDirectory: cwd, format: .pdf)
        #expect(t.url.path == "/cwd/sub/letter.pdf")
        let home = OutputName.resolve("~/x", bareNameDirectory: dir, workingDirectory: cwd, format: .png)
        #expect(home.url.path == FileManager.default.homeDirectoryForCurrentUser.path + "/x.png")
    }

    @Test func extensionSelectsFormat() {
        let t = OutputName.resolve("photo.JPG", bareNameDirectory: dir, workingDirectory: cwd, format: .pdf)
        #expect(t.format == .jpeg)
        #expect(t.url.lastPathComponent == "photo.JPG")
        #expect(OutputName.resolve("a.tiff", bareNameDirectory: dir, workingDirectory: cwd, format: .pdf).format == .tiff)
    }

    @Test func unknownExtensionIsPartOfName() {
        let t = OutputName.resolve("report.v2", bareNameDirectory: dir, workingDirectory: cwd, format: .pdf)
        #expect(t.url.lastPathComponent == "report.v2.pdf")
    }

    @Test func fixedFormat() {
        let t = OutputName.resolve("a.jpg", bareNameDirectory: dir, workingDirectory: cwd, format: .pdf, formatIsFixed: true)
        #expect(t.url.lastPathComponent == "a.jpg.pdf")
        #expect(t.format == .pdf)
    }
}
