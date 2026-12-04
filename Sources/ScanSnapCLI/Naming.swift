// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import ScanSnapCore

/// Works out the proposed name of a session's document: from the text of
/// its first pages, which the extractor reads once they are known, and
/// from the names already in the destination.
final class Naming: @unchecked Sendable {
    /// A proposed name and where it came from.
    struct Proposal: Equatable, Sendable {
        var stem: String
        /// The template it was rendered from, for `{n}` on a collision.
        var template: NameTemplate?
        /// For the PDF's metadata.
        var fields: NameFields
        /// Where its form came from, for `-v`.
        var form: String
        /// Said after the name at normal verbosity: the date is the scan
        /// date, because the document showed none.
        var note: String?
        var isFallback = false
    }

    /// The extractor's answer and what it was asked.
    struct Answered: Sendable {
        var request: NamingRequest
        var result: ExtractorResult
    }

    static let timeout = 20.0
    static let maxCharacters = 13_000
    static let recordName = "naming.toml"

    let settings: Settings
    let directory: URL
    let extractor: (any NameExtractor)?
    let console: Console
    let order: Settings.DuplexOrder
    let calendar = Calendar.current
    let read: FolderNames
    let families: [NameFamily]
    let convention: NameConvention?
    let examples: [String]
    /// The rules of names.toml that may apply to the destination, in the
    /// file's order.
    let rules: [NameRule]
    /// `{folder_year}`: the year the destination's path names.
    let folderYear: Int?
    /// The word list, for telling words printed in capitals from acronyms.
    let isWord: (@Sendable (String) -> Bool)?

    /// The rule that names the document, with the date its name takes and
    /// the phrases found.
    struct RuleMatch: Sendable {
        var rule: NameRule
        var date: DateCandidate?
        var found: [String]
        var needsModel: Bool { rule.template.fields.contains { !$0.isAlwaysKnown } }
    }

    private let lock = NSLock()
    private var asked: NamingText?
    private var pending: Task<Void, Never>?
    private var answered: Answered?
    /// The text was settled without an answer coming (no text, or none of
    /// it usable): the proposal no longer waits.
    private var settled = false
    private var recorded: String?
    /// Whether the rules were tried on the text of the first pages (or there
    /// are none), and the one that applied.
    private var ruleDecided: Bool
    private var ruleMatch: RuleMatch?
    /// The pages the decision read: decided again at the end of the session
    /// when more of the first three pages came.
    private var rulePagesRead = 0
    /// The rules were tried on all the pages they read.
    private var ruleFinal = false
    private var onChange: (@Sendable () -> Void)?

    /// `extractor` nil: no model (recognition off, `name.extract` off, or
    /// the model unavailable, which `unavailable` says).
    init(settings: Settings, directory: URL, extractor: (any NameExtractor)?, unavailable: String? = nil,
         rules: NameRules = NameRules(), isWord: (@Sendable (String) -> Bool)? = nil, console: Console) {
        self.isWord = isWord
        self.settings = settings
        self.directory = directory
        self.rules = settings.name.rules ? rules.applicable(to: directory) : []
        folderYear = NameRules.folderYear(directory)
        ruleDecided = self.rules.isEmpty
        self.extractor = extractor
        self.console = console
        order = settings.scan.duplexOrder
        let name = settings.name
        read = FolderNames.read(directory, extension: settings.output.format.fileExtension)
        let stems = read.names.map(\.stem)
        if name.follow {
            families = NameFamily.detect(read.names)
            let convention = NameConvention.detect(stems, fallback: name.fallback, dateFormat: name.dateFormat,
                                                   timeFormat: name.timeFormat)
            self.convention = convention
        } else {
            families = []
            convention = nil
        }
        examples = Array(stems.prefix(name.examples))
        if extractor == nil { settled = true }
        if let unavailable { console.detail("name: no extractor, \(unavailable)") }
        if !rules.rules.isEmpty, settings.name.rules {
            console.detail("name: \(self.rules.count) of \(rules.rules.count) rule\(rules.rules.count == 1 ? "" : "s") in "
                + "\(NameRules.fileName) can apply to \(directory.path)")
        }
        if name.follow {
            let where_ = read.folders.count > 1 ? "\(read.folders.count) folders" : directory.path
            let dominant = NameFamily.dominant(families, names: read.names.count)
            console.detail("name: \(read.names.count) names in \(where_), \(families.count) famil\(families.count == 1 ? "y" : "ies")"
                + (dominant.map { ", \($0.members) of them like \($0.newest), which new documents follow" } ?? ""))
        }
    }

    /// Called when the proposal may have changed.
    func observe(_ change: @escaping @Sendable () -> Void) {
        lock.withLock { onChange = change }
    }

    /// Proposes the name recorded by an earlier run for the same
    /// destination, whatever the folder holds now (`--reprocess`). A
    /// recorded fallback is not reused: the document may name itself now.
    func useRecorded(in folder: URL) {
        guard let text = try? String(contentsOf: folder.appending(path: Self.recordName), encoding: .utf8) else { return }
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let raw = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard raw.count >= 2, raw.hasPrefix("\""), raw.hasSuffix("\"") else { continue }
            values[key] = Self.unquoted(String(raw.dropFirst().dropLast()))
        }
        guard let stem = values["proposed_name"], values["directory"] == directory.standardizedFileURL.path,
              values["fallback"] != "true" else { return }
        lock.withLock {
            recorded = stem
            settled = true
        }
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func unquoted(_ text: String) -> String {
        var result = ""
        var escaped = false
        for c in text {
            if escaped {
                result.append(c)
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else {
                result.append(c)
            }
        }
        return result
    }

    /// Records the proposed name in the session folder.
    func record(_ proposal: Proposal, in folder: URL) {
        let lines = [
            "# The proposed name, which --reprocess proposes again for the same directory.",
            "proposed_name = \(Self.quoted(proposal.stem))",
            "directory = \(Self.quoted(directory.standardizedFileURL.path))",
            "form = \(Self.quoted(proposal.form))",
            "fallback = \"\(proposal.isFallback)\"",
        ]
        try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: Self.recordName))
    }

    /// Considers the pages known so far (in reading order, with their
    /// text, nil while pending): once the text to name by is settled, or
    /// `final`, the extractor is asked, unless it was asked the same.
    func consider(_ pages: [(text: PageText?, blank: Bool)], final: Bool) {
        guard lock.withLock({ recorded == nil }) else { return }
        decideRule(pages, final: final)
        // A rule whose name needs no words from the document is known now.
        if let match = lock.withLock({ ruleMatch }), !match.needsModel {
            settle()
            return
        }
        guard let extractor else {
            if final { settle() }
            return
        }
        guard let text = NamingText.select(pages, maxCharacters: Self.maxCharacters) else {
            if final { settle() }
            return
        }
        guard text.complete || final else { return }
        let dates = DateCandidate.find(text.pages.map { ($0, pages[$0 - 1].text!) }, calendar: calendar)
        var request = NamingRequest(text: text, dates: dates, families: families, names: read.names.count, examples: examples,
                                    guidance: settings.name.instructions, maxWords: settings.name.maxWords,
                                    folderYear: read.folderYear)
        if case let .tags(tags) = settings.ocr.languages { request.languages = tags }
        let start: Bool = lock.withLock {
            if let asked, asked.text == text.text, asked.pages == text.pages { return false }
            asked = text
            return true
        }
        guard start else { return }
        let console = self.console
        let task = Task { [self] in
            let result = await extractor.answer(request, timeout: Self.timeout)
            console.detail("name: extractor read pages \(text.pages.map(String.init).joined(separator: ", ")), "
                + "\(text.text.count) characters\(result.cut > 0 ? " (\(result.cut) left out)" : ""), "
                + "\(dates.count) date\(dates.count == 1 ? "" : "s"), "
                + "\(result.description)")
            let change: (@Sendable () -> Void)? = lock.withLock {
                // A later question supersedes this one.
                guard asked == text else { return nil }
                answered = Answered(request: request, result: result)
                settled = true
                return onChange
            }
            change?()
        }
        lock.withLock { pending = task }
    }

    private func settle() {
        let change: (@Sendable () -> Void)? = lock.withLock {
            guard !settled || !ruleDecided else { return nil }
            settled = true
            ruleDecided = true
            return onChange
        }
        change?()
    }

    /// The pages the rules read: the first three that are not blank, with
    /// their numbers. Nil while one of them is still being read, or while
    /// fewer than three are known and more may come, unless the text known
    /// is long enough to name the document by (then the rules are tried
    /// on it, and again at the end).
    static func rulePages(_ pages: [(text: PageText?, blank: Bool)], final: Bool) -> [(number: Int, text: PageText)]? {
        var result: [(number: Int, text: PageText)] = []
        for (index, page) in pages.enumerated() where !page.blank {
            guard let text = page.text else { break }
            result.append((index + 1, text))
            if result.count == NamingText.maxPages { return result }
        }
        if final { return result }
        let length = result.reduce(0) { $0 + $1.text.lines.reduce(0) { $0 + $1.text.count + 1 } }
        return length >= NamingText.coverSheet ? result : nil
    }

    /// Tries the rules in order on the text of the first pages, once it is
    /// known: the first that applies names the document.
    private func decideRule(_ pages: [(text: PageText?, blank: Bool)], final: Bool) {
        guard !rules.isEmpty, let used = Self.rulePages(pages, final: final) else { return }
        // Decided once on the pages known, and again only when more came.
        guard lock.withLock({ !ruleDecided || used.count > rulePagesRead }) else { return }
        let text = used.flatMap { $0.text.lines.map(\.text) }.joined(separator: "\n")
        let (rule, skipped) = NameRules(rules).choose(directory: directory, text: text)
        for rule in skipped {
            console.detail("name: rule \(rule.number) of \(NameRules.fileName) applies, but no folder on the path of "
                + "\(directory.path) is named for a year, so it is skipped")
        }
        var match: RuleMatch?
        if let rule, !used.isEmpty {
            let dates = DateCandidate.find(used, calendar: calendar)
            let found = rule.found(normalized: Array(NameRules.normalized(text).unicodeScalars))
            match = RuleMatch(rule: rule, date: DateCandidate.ruleDate(dates, firstPage: used[0].number), found: found)
            console.detail("name: rule \(rule.number) of \(NameRules.fileName) applies: "
                + found.map { "\"\($0)\"" }.joined(separator: ", ") + " found")
        }
        let change: (@Sendable () -> Void)? = lock.withLock {
            let changed = !ruleDecided || ruleMatch?.rule != match?.rule
            ruleDecided = true
            ruleMatch = match
            rulePagesRead = used.count
            ruleFinal = final || used.count == NamingText.maxPages
            return changed ? onChange : nil
        }
        change?()
    }

    /// Waits until the proposal is settled: reads the text of the first
    /// pages that are not blank from `queue` (all processed by now), asks
    /// the extractor if it was not asked about them, and waits for its
    /// answer.
    func settle(queue: ProcessingQueue?) async {
        if lock.withLock({ recorded != nil || (settled && ruleDecided && (rules.isEmpty || ruleFinal) && pending == nil) }) { return }
        if let queue, extractor != nil || !rules.isEmpty {
            let entries = await queue.processed(order: order)
            var pages: [(text: PageText?, blank: Bool)] = []
            for entry in entries {
                if entry.blank {
                    pages.append((nil, true))
                    continue
                }
                pages.append((await queue.text(for: entry), false))
                let textDone = extractor == nil
                    || NamingText.select(pages, maxCharacters: Self.maxCharacters).map(\.complete) == true
                let rulesDone = rules.isEmpty || pages.filter { !$0.blank }.count >= NamingText.maxPages
                if textDone && rulesDone { break }
            }
            consider(pages, final: true)
        } else {
            settle()
        }
        while let task = lock.withLock({ pending }) {
            await task.value
            // Done unless a newer question replaced it meanwhile.
            if lock.withLock({ pending == task }) { break }
        }
        settle()
    }

    /// Whether the proposal is known: no answer is expected, or it came.
    var isSettled: Bool { lock.withLock { settled && ruleDecided } }

    /// The name a rule gives: its template exactly as written, the date by
    /// the fixed rule, and words from the extractor where the template
    /// asks for them. Nil while those are pending, and when the extractor
    /// gave none (the proposal goes on without the rule).
    private func ruleProposal(_ match: RuleMatch, fields: NameFields, settled: Bool, answered: Answered?,
                              scanDate: Date) -> Proposal? {
        if match.needsModel, !settled { return nil }
        var fields = fields
        fields.documentDate = match.date?.date(calendar: calendar)
        fields.folderYear = folderYear
        if match.needsModel, let answered, let answer = answered.result.answer {
            let resolved = answered.request.resolve(answer, scanDate: scanDate, calendar: calendar, isWord: isWord)
            fields.title = resolved.title
            fields.sender = resolved.sender
            fields.kind = resolved.kind
            fields = fields.checked(against: answered.request.text.text)
        }
        let builder = NameBuilder(settings: settings.name, timeZone: calendar.timeZone)
        guard let stem = builder.render(match.rule.template, fields, counter: nil) else {
            console.detail("name: rule \(match.rule.number) gives no name: the extractor gave no words for its template")
            return nil
        }
        var note: String?
        if match.date == nil, match.rule.template.fields.contains(.date) {
            note = "date: \(calendar.isDateInToday(scanDate) ? "today" : "the scan date"), none found in the document"
        }
        let form = "by rule \(match.rule.number) of \(NameRules.fileName), \(match.rule.template)"
            + (match.rule.folder.map { " in \($0)" } ?? "") + ": " + match.found.map { "\"\($0)\"" }.joined(separator: ", ")
        return Proposal(stem: stem, template: match.rule.template, fields: fields, form: form, note: note)
    }

    /// The proposal for `pages` pages first fed at `scanDate`; nil while the
    /// extractor's answer is pending.
    func proposal(pages: Int, scanDate: Date) -> Proposal? {
        let (recorded, settled, answered, ruleDecided, ruleMatch) = lock.withLock {
            (self.recorded, self.settled, self.answered, self.ruleDecided, self.ruleMatch)
        }
        var fields = NameFields(scanDate: scanDate, pages: pages, profile: settings.profileName)
        if let recorded {
            return Proposal(stem: recorded, template: nil, fields: fields, form: "recorded in the session folder")
        }
        guard ruleDecided else { return nil }
        if let ruleMatch, let proposal = ruleProposal(ruleMatch, fields: fields, settled: settled, answered: answered,
                                                      scanDate: scanDate) {
            return proposal
        }
        guard settled else { return nil }
        var resolved: NamingRequest.Resolved?
        if let answered, let answer = answered.result.answer {
            resolved = answered.request.resolve(answer, scanDate: scanDate, calendar: calendar, isWord: isWord)
            fields.title = resolved?.title
            fields.sender = resolved?.sender
            fields.kind = resolved?.kind
            fields.documentDate = resolved?.date?.date(calendar: calendar)
            fields = fields.checked(against: answered.request.text.text)
        }
        let dateNote: String? = {
            guard fields.documentDate == nil, answered != nil else { return nil }
            let when = calendar.isDateInToday(scanDate) ? "today" : "the scan date"
            return answered?.request.dates.isEmpty == true ? "date: \(when), none found in the document"
                : "date: \(when), none of the document's dates chosen"
        }()
        if let resolved, let family = resolved.family, let name = resolved.familyName {
            let stem = NameBuilder.safeFileName(name, ascii: false)
            if !stem.isEmpty {
                var form = "like \(family.members) names such as \(family.newest)"
                let sources = family.sources
                if !sources.isEmpty { form += "; " + sources.joined(separator: "; ") }
                return Proposal(stem: stem, template: nil, fields: fields, form: form,
                                note: family.hasDate ? dateNote : nil)
            }
        }
        let builder = NameBuilder(settings: settings.name, timeZone: calendar.timeZone, convention: convention)
        let (stem, form) = builder.proposal(fields)
        var setAside = ""
        if let reason = resolved?.familySetAside { setAside = " (the folder's series does not apply: \(reason))" }
        switch form {
        case .folder:
            let description = builder.convention.map { "following \($0.names) names in \(directory.path): "
                + $0.describe(example: scanDate, builder: builder) } ?? "following the folder"
            return Proposal(stem: stem, template: nil, fields: fields, form: description + setAside, note: dateNote)
        case .template:
            let template = settings.name.template
            let usesDate = template.fields.contains(.date)
            return Proposal(stem: stem, template: template, fields: fields, form: "from the template \(template)" + setAside,
                            note: usesDate ? dateNote : nil)
        case .fallback:
            let reason: String
            if let answered {
                if case let .none(why) = answered.result.path { reason = why } else { reason = "the answer held no title" }
            } else if extractor == nil {
                reason = "no extractor"
            } else {
                reason = "no text to name by"
            }
            return Proposal(stem: stem, template: settings.name.fallback, fields: fields,
                            form: "the fallback \(settings.name.fallback): \(reason)", isFallback: true)
        }
    }
}
