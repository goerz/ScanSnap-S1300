// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

private struct Vectors: Decodable {
    struct Match: Decodable { var phrase: String; var text: String; var found: Bool; var key_length: Int; var note: String }
    struct In: Decodable { var `in`: String; var folder: String; var applies: Bool; var note: String }
    struct Year: Decodable { var folder: String; var year: Int?; var note: String }
    struct Rule: Decodable { var match: [String]; var template: String; var `in`: String? }
    struct Case: Decodable {
        var rules: [Rule]; var pages: [String]; var folder: String; var date: String
        var rule: Int?; var name: String?; var note: String
    }
    var home: String
    var match: [Match]
    var `in`: [In]
    var folder_year: [Year]
    var rules: [Case]

    static func load() throws -> Vectors {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/naming/rule-vectors.json")
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }
}

private func defaults() throws -> Settings {
    try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]), overrides: []).settings
}

@Suite struct NameRuleVectors {
    @Test func phrases() throws {
        for c in try Vectors.load().match {
            let rule = NameRule(number: 1, match: [c.phrase], template: try NameTemplate(parsing: "x"))
            #expect(NameRules.normalized(c.phrase).unicodeScalars.count == c.key_length, "\(c.note)")
            #expect(rule.matches(normalized: Array(NameRules.normalized(c.text).unicodeScalars)) == c.found, "\(c.note)")
        }
    }

    @Test func folders() throws {
        let vectors = try Vectors.load()
        for c in vectors.in {
            let rule = NameRule(number: 1, match: ["x"], folder: c.in, template: try NameTemplate(parsing: "x"))
            #expect(rule.applies(to: URL(filePath: c.folder), home: URL(filePath: vectors.home)) == c.applies, "\(c.note)")
        }
        for c in vectors.folder_year {
            #expect(NameRules.folderYear(URL(filePath: c.folder)) == c.year, "\(c.note)")
        }
    }

    @Test func rules() throws {
        let vectors = try Vectors.load()
        let settings = try defaults()
        let builder = NameBuilder(settings: settings.name, timeZone: TimeZone(identifier: "UTC")!)
        for c in vectors.rules {
            var rules: [NameRule] = []
            for (index, r) in c.rules.enumerated() {
                rules.append(NameRule(number: index + 1, match: r.match, folder: r.in,
                                      template: try NameTemplate(parsing: r.template, rules: true)))
            }
            let folder = URL(filePath: c.folder)
            let (rule, _) = NameRules(rules).choose(directory: folder, text: c.pages.prefix(3).joined(separator: "\n"),
                                                    home: URL(filePath: vectors.home))
            #expect(rule?.number == c.rule, "\(c.note)")
            guard let rule else { continue }
            let date = try Date(c.date + "T12:00:00Z", strategy: .iso8601)
            let fields = NameFields(documentDate: date, scanDate: date, pages: 1, profile: "default",
                                    folderYear: NameRules.folderYear(folder))
            #expect(builder.render(rule.template, fields, counter: nil) == c.name, "\(c.note)")
        }
    }
}

@Suite struct NameRuleFile {
    @Test func aFileOfRules() throws {
        let rules = try NameRules.parse("""
            [[rule]]
            match = ["Riverton Water", "Amount Due"]
            template = "{date}_Water_Bill"

            [[rule]]
            in = "~/Taxes/*"
            match = ["Form 1099-INT"]
            template = "1099-INT_{folder_year}"
            """)
        #expect(rules.rules.map(\.number) == [1, 2])
        #expect(rules.rules[1].folder == "~/Taxes/*" && rules.rules[1].template.fields == [.folder_year])
        #expect(try NameRules.parse("").rules.isEmpty)
    }

    @Test func errorsAreFoundAtStartup() {
        func error(_ source: String) -> String? {
            do {
                _ = try NameRules.parse(source)
                return nil
            } catch {
                return error.message
            }
        }
        #expect(error("[[rule]]\nmatch = [\"A b\"]\ntemplate = \"x\"\ndate_format = \"%Y\"")
            == "names.toml: rule 1: unknown key \"date_format\" (keys: match, in, template)")
        #expect(error("[[rule]]\nmatch = []\ntemplate = \"x\"")
            == "names.toml: rule 1: \"match\" is empty, so the rule would apply to every document")
        #expect(error("[[rule]]\nmatch = [\"--\"]\ntemplate = \"x\"")
            == "names.toml: rule 1: the phrase \"--\" has no letters or digits")
        #expect(error("[[rule]]\nmatch = [\"Ab\"]\ntemplate = \"{datum}\"")?.hasPrefix("names.toml: rule 1: template: unknown field \"{datum}\"") == true)
        #expect(error("[[rule]]\nmatch = [\"Ab\"]\ntemplate = \"{title:%Y}\"")
            == "names.toml: rule 1: template: \"{title:%Y}\": only date fields take a format")
        #expect(error("rules = 1") == "names.toml: unknown key \"rules\"; rules are written as [[rule]] tables")
    }

    @Test func noFileIsNoRules() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-no-rules-\(UUID().uuidString)/names.toml")
        #expect(try NameRules.load(url).rules.isEmpty)
    }

    @Test func aRuleTakesItsDateFromTheFirstPage() {
        func date(_ day: Int, page: Int, top: Bool) -> DateCandidate {
            DateCandidate(year: 2026, month: 3, day: day, page: page, top: top)
        }
        // The first page is the first that is not blank (here page 2).
        #expect(DateCandidate.ruleDate([date(1, page: 2, top: false), date(2, page: 2, top: true)], firstPage: 2)?.day == 2)
        #expect(DateCandidate.ruleDate([date(1, page: 2, top: false), date(3, page: 3, top: true)], firstPage: 2)?.day == 1)
        // A date found only on a later page is not taken: the scan date is.
        #expect(DateCandidate.ruleDate([date(3, page: 3, top: true)], firstPage: 2) == nil)
    }

    @Test func folderYearIsForRulesOnly() {
        #expect(throws: NameTemplate.ParseError.self) { try NameTemplate(parsing: "{folder_year}_{title}") }
        #expect((try? NameTemplate(parsing: "{folder_year}_x", rules: true)) != nil)
    }

    @Test func aDateFieldTakesItsFormatInEveryTemplate() throws {
        let settings = try defaults()
        let builder = NameBuilder(settings: settings.name, timeZone: TimeZone(identifier: "UTC")!)
        let date = try Date("2026-03-14T12:00:00Z", strategy: .iso8601)
        let fields = NameFields(documentDate: date, scanDate: date, title: "Bill", pages: 1, profile: "default")
        #expect(builder.render(try NameTemplate(parsing: "{date:%Y-%m}_{title}_{date:%Y}"), fields, counter: nil) == "2026-03_Bill_2026")
        // Month names in English, whatever the system's language.
        #expect(builder.render(try NameTemplate(parsing: "{date:%b_%Y}"), fields, counter: nil) == "Mar_2026")
        #expect(builder.render(try NameTemplate(parsing: "{scan_date:%d.%m.%Y}"), fields, counter: nil) == "14.03.2026")
    }
}
