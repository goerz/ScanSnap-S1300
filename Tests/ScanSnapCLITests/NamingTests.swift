// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore
@testable import ScanSnapMac

/// Answers with fixed values and counts how often it was asked.
private final class StandInExtractor: NameExtractor, @unchecked Sendable {
    let values: [String: String]
    let path: ExtractorResult.Path
    private let lock = NSLock()
    private var requests: [NamingRequest] = []

    init(_ values: [String: String], path: ExtractorResult.Path = .guided) {
        self.values = values
        self.path = path
    }

    var asked: [NamingRequest] { lock.withLock { requests } }

    func prewarm() {}

    func answer(_ request: NamingRequest, timeout: Double) async -> ExtractorResult {
        lock.withLock { requests.append(request) }
        if case .none = path { return ExtractorResult(answer: nil, path: path, seconds: 0) }
        return ExtractorResult(answer: NameAnswer(values), path: path, seconds: 0)
    }
}

private func page(_ lines: [String]) -> PageText {
    PageText(width: 2550, height: 3300, resolution: 300, source: "test", lines: lines.enumerated().map { index, text in
        let y = Double(index) * 60 + 100
        let box = TextQuad(topLeft: TextPoint(100, y), topRight: TextPoint(1000, y), bottomRight: TextPoint(1000, y + 40),
                           bottomLeft: TextPoint(100, y + 40))
        return TextLine(text: text, confidence: 1, box: box, words: [TextWord(text: text, box: box)])
    })
}

@Suite struct ProposedNames {
    private func folder(_ names: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-naming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for name in names { try Data().write(to: url.appending(path: name)) }
        return url
    }

    private func settings(_ values: [String: TOMLValue] = [:]) throws -> Settings {
        try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]),
                                     overrides: values.map { Override(path: $0.key, value: $0.value, option: "--set") }).settings
    }

    private let scanDate = ISO8601DateFormatter().date(from: "2026-12-03T15:00:00Z")!

    @Test func aFamilyNamesTheDocumentAndTheNameIsRecorded() async throws {
        let directory = try folder(["2026-11-03_Water_Bill.pdf", "2026-10-02_Water_Bill.pdf", "2026-09-01_Water_Bill.pdf",
                                    "2026-08-01_Water_Bill.pdf", "2026-08-15_Doctor_Visit.pdf"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let extractor = StandInExtractor(["title": "Water", "date": "2026-11-28"])
        let naming = Naming(settings: try settings(), directory: directory, extractor: extractor, console: Console(level: .quiet))
        #expect(naming.proposal(pages: 1, scanDate: scanDate) == nil)
        // One short page is a cover sheet: the selection waits for the next page.
        naming.consider([(page(["City Water", "Bill of November 28, 2026"]), false), (nil, false)], final: false)
        #expect(extractor.asked.isEmpty)
        naming.consider([(page(["City Water", "Bill of November 28, 2026"]), false), (nil, true)], final: true)
        await naming.settle(queue: nil)
        let proposal = try #require(naming.proposal(pages: 1, scanDate: scanDate))
        #expect(proposal.stem == "2026-11-28_Water_Bill")
        #expect(proposal.form == "like 4 names such as 2026-11-03_Water_Bill")
        #expect(proposal.note == nil)
        #expect(extractor.asked.count == 1)
        // The same question is not asked twice.
        naming.consider([(page(["City Water", "Bill of November 28, 2026"]), false)], final: true)
        await naming.settle(queue: nil)
        #expect(extractor.asked.count == 1)

        let session = try folder([])
        defer { try? FileManager.default.removeItem(at: session) }
        naming.record(proposal, in: session)
        let again = Naming(settings: try settings(), directory: directory, extractor: extractor, console: Console(level: .quiet))
        again.useRecorded(in: session)
        #expect(again.proposal(pages: 1, scanDate: scanDate)?.stem == "2026-11-28_Water_Bill")
        // Another destination does not take it.
        let elsewhere = Naming(settings: try settings(), directory: session, extractor: extractor, console: Console(level: .quiet))
        elsewhere.useRecorded(in: session)
        #expect(elsewhere.proposal(pages: 1, scanDate: scanDate) == nil)
    }

    @Test func recordsInTheEarlierFormatAreStillRead() throws {
        let directory = try folder([])
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = try folder([])
        defer { try? FileManager.default.removeItem(at: session) }
        let file = session.appending(path: Naming.recordName)
        func recorded(fallback: String) throws -> String? {
            // As written before the record went through the TOML writer:
            // every value a quoted string, the fallback too.
            try Data("""
                # The proposed name, which --reprocess proposes again for the same directory.
                proposed_name = "2026-11-28_Water_\\\"Bill\\\""
                directory = "\(directory.standardizedFileURL.path)"
                form = "like 4 names"
                fallback = \(fallback)

                """.utf8).write(to: file)
            let naming = Naming(settings: try settings(), directory: directory, extractor: nil, console: Console(level: .quiet))
            naming.useRecorded(in: session)
            return naming.proposal(pages: 1, scanDate: scanDate)?.stem
        }
        #expect(try recorded(fallback: "\"false\"") == "2026-11-28_Water_\"Bill\"")
        #expect(try recorded(fallback: "\"true\"") != "2026-11-28_Water_\"Bill\"")
        #expect(try recorded(fallback: "false") == "2026-11-28_Water_\"Bill\"")
        #expect(try recorded(fallback: "true") != "2026-11-28_Water_\"Bill\"")
    }

    @Test func withoutADateTheScanDateIsSaidToBeUsed() async throws {
        let directory = try folder([])
        defer { try? FileManager.default.removeItem(at: directory) }
        let extractor = StandInExtractor(["title": "Garden club newsletter", "date": "none"])
        let naming = Naming(settings: try settings(), directory: directory, extractor: extractor, console: Console(level: .quiet))
        naming.consider([(page(Array(repeating: "Garden club news about the spring planting and the next meetings", count: 6)), false)],
                        final: false)
        await naming.settle(queue: nil)
        let past = ISO8601DateFormatter().date(from: "2025-01-15T15:00:00Z")!
        let proposal = try #require(naming.proposal(pages: 1, scanDate: past))
        #expect(proposal.stem == "2025-01-15_Garden_club_newsletter")
        #expect(proposal.note == "date: the scan date, none found in the document")
        #expect(proposal.form == "from the template {date}_{title}")
    }

    @Test func untrustedFieldsCannotLeaveTheDirectory() async throws {
        let directory = try folder([])
        defer { try? FileManager.default.removeItem(at: directory) }
        let extractor = StandInExtractor(["title": "../../etc/passwd\u{0}\nx", "sender": "Nobody"], path: .plain(complete: false))
        let naming = Naming(settings: try settings(["name.template": .string("{title}_{sender}")]), directory: directory,
                            extractor: extractor, console: Console(level: .quiet))
        naming.consider([(page(Array(repeating: "A letter long enough to be read as the whole document text.", count: 6)), false)],
                        final: true)
        await naming.settle(queue: nil)
        let proposal = try #require(naming.proposal(pages: 1, scanDate: scanDate))
        #expect(!proposal.stem.contains("/") && !proposal.stem.contains("\n") && !proposal.stem.contains("\u{0}"))
        // The sender is not in the text, so the template lacks a field and the fallback names it.
        #expect(proposal.isFallback)
    }

    @Test func noAnswerGivesTheFallback() async throws {
        let directory = try folder([])
        defer { try? FileManager.default.removeItem(at: directory) }
        let naming = Naming(settings: try settings(), directory: directory,
                            extractor: StandInExtractor([:], path: .none("no answer within 20 s")), console: Console(level: .quiet))
        naming.consider([(page(["Some text"]), false)], final: true)
        await naming.settle(queue: nil)
        let proposal = try #require(naming.proposal(pages: 1, scanDate: scanDate))
        #expect(proposal.isFallback)
        #expect(proposal.form.hasSuffix("no answer within 20 s"))
        // Without an extractor the proposal does not wait.
        let none = Naming(settings: try settings(), directory: directory, extractor: nil, console: Console(level: .quiet))
        #expect(none.proposal(pages: 1, scanDate: scanDate)?.isFallback == true)
    }
}

@Suite struct NamesByRules {
    private func folder(_ path: String = "Bills", names: [String] = []) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "scansnap-rules-\(UUID().uuidString)/\(path)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for name in names { try Data().write(to: url.appending(path: name)) }
        return url
    }

    private func settings(_ values: [String: TOMLValue] = [:]) throws -> Settings {
        try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]),
                                     overrides: values.map { Override(path: $0.key, value: $0.value, option: "--set") }).settings
    }

    private let scanDate = ISO8601DateFormatter().date(from: "2026-12-03T15:00:00Z")!

    private let rules = try! NameRules.parse("""
        [[rule]]
        match = ["Riverton Water", "Amount Due"]
        template = "{date}_Water_Bill"

        [[rule]]
        match = ["Example Bank"]
        template = "Example_Bank_{title}_{date:%Y}"

        [[rule]]
        match = ["Form 1099-INT"]
        template = "1099-INT_{folder_year}"
        """)

    private let bill = page(["Riverton Water Authority", "Bill of November 28, 2026", "Amount Due $41.20",
                             "Please pay by December 15, 2026. Questions? Call the office at any time during the week.",
                             "Your water use this period was 4,100 gallons, about the same as in the same period last year.",
                             "Thank you for paying on time. Payments can be made online, by mail, or at the office."])

    @Test func aRuleNamesTheDocumentWithoutTheModel() async throws {
        // The folder holds a series of another form: the rule outranks it.
        let directory = try folder(names: ["Water_2026-11.pdf", "Water_2026-10.pdf", "Water_2026-09.pdf"])
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let extractor = StandInExtractor(["title": "Water"])
        let naming = Naming(settings: try settings(), directory: directory, extractor: extractor, rules: rules,
                            console: Console(level: .quiet))
        // A short first page waits for the next ones.
        naming.consider([(page(["Riverton Water", "Amount Due"]), false)], final: false)
        #expect(naming.proposal(pages: 1, scanDate: scanDate) == nil)
        naming.consider([(bill, false)], final: false)
        // Known as soon as a page of text is, and the model is not asked.
        let proposal = try #require(naming.proposal(pages: 1, scanDate: scanDate))
        #expect(proposal.stem == "2026-11-28_Water_Bill")
        #expect(proposal.form == "by rule 1 of names.toml, {date}_Water_Bill: \"Riverton Water\", \"Amount Due\"")
        await naming.settle(queue: nil)
        #expect(extractor.asked.isEmpty)
    }

    @Test func aRuleWithWordsWaitsForTheModel() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let extractor = StandInExtractor(["title": "Loan Statement", "date": "2026-11-30"])
        let naming = Naming(settings: try settings(), directory: directory, extractor: extractor, rules: rules,
                            console: Console(level: .quiet))
        let text = page(["Example Bank", "Statement of October 31, 2026", "Loan account", "Balance $1,000.00",
                         "Interest charged this period is listed below, with the payments received and their dates."])
        naming.consider([(text, false)], final: true)
        await naming.settle(queue: nil)
        let proposal = try #require(naming.proposal(pages: 1, scanDate: scanDate))
        // The date is the rule's (the first at the top), not the model's.
        #expect(proposal.stem == "Example_Bank_Loan_Statement_2026")
        #expect(extractor.asked.count == 1)
    }

    @Test func folderYearAndItsAbsence() async throws {
        let text = page(["Form 1099-INT", "Interest Income for 2026"])
        let year = try folder("Taxes/2026/Forms")
        defer { try? FileManager.default.removeItem(at: year.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()) }
        let naming = Naming(settings: try settings(), directory: year, extractor: nil, rules: rules, console: Console(level: .quiet))
        naming.consider([(text, false)], final: true)
        #expect(naming.proposal(pages: 1, scanDate: scanDate)?.stem == "1099-INT_2026")

        // Without a year on the path, the rule is skipped: the template applies.
        let plain = try folder("Inbox")
        defer { try? FileManager.default.removeItem(at: plain.deletingLastPathComponent()) }
        let other = Naming(settings: try settings(["name.template": .string("{date}_{profile}")]), directory: plain,
                           extractor: nil, rules: rules, console: Console(level: .quiet))
        other.consider([(text, false)], final: true)
        #expect(other.proposal(pages: 1, scanDate: scanDate)?.stem == "2026-12-03_default")
    }

    @Test func rulesCanBeTurnedOff() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let naming = Naming(settings: try settings(["name.rules": .bool(false), "name.template": .string("{scan_date}_{profile}")]),
                            directory: directory, extractor: nil, rules: rules, console: Console(level: .quiet))
        naming.consider([(bill, false)], final: true)
        #expect(naming.proposal(pages: 1, scanDate: scanDate)?.stem == "2026-12-03_default")
    }

    @Test func showConfigCountsTheRules() throws {
        let settings = try settings()
        let directory = URL(filePath: "/tmp/somewhere")
        #expect(ScanSnapCommand.rulesSummary(rules, settings: settings, directory: directory)
            == "# names.toml: 3 rules, 3 of them can apply to /tmp/somewhere\n")
        #expect(ScanSnapCommand.rulesSummary(NameRules(), settings: settings, directory: directory) == "# names.toml: no rules\n")
    }
}

@Suite struct DocumentLanguage {
    /// A letter in English with a logo read as a Japanese character, as
    /// Vision once did; the model then wrote the title in Japanese.
    @Test func aStrayGlyphDoesNotChangeTheLanguage() {
        let letter = """
            お®
            Example Mutual Company
            100 Main Street
            Springfield
            RENEWAL NOTICE
            Your membership renews on March 3 2027 unless you cancel it.
            The enclosed card lists the services that are included this year.
            Please keep this letter with your records. No payment is due today.
            """
        #expect(FoundationModelsExtractor.language(of: letter) == "English")
        #expect(FoundationModelsExtractor.language(of: "Sehr geehrte Damen und Herren, anbei erhalten Sie die Rechnung für den Monat November.") == "German")
        #expect(FoundationModelsExtractor.language(of: "12 34 56") == nil)
    }

    /// With `ocr.languages` set, the choice is among those languages: a
    /// short Dutch note is taken as German or English, never as Dutch.
    @Test func theOCRLanguagesLimitTheChoice() {
        let dutch = "Hartelijk dank voor uw bestelling. De rekening volgt binnenkort per post."
        #expect(FoundationModelsExtractor.language(of: dutch) == "Dutch")
        let limited = FoundationModelsExtractor.language(of: dutch, among: ["en-US", "de-DE"], sureness: 0)
        #expect(limited == "German" || limited == "English")
        #expect(FoundationModelsExtractor.language(of: "お® Example Mutual Company, renewal notice", among: ["en-US", "de-DE"]) == "English")
    }
}
