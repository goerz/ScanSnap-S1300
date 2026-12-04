// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCLI
@testable import ScanSnapCore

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
