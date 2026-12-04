// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

private let fallback = try! NameTemplate(parsing: "{scan_date}-{scan_time}")

private func detect(_ stems: [String]) -> NameConvention {
    NameConvention.detect(stems, fallback: fallback, dateFormat: "%Y-%m-%d", timeFormat: "%H-%M-%S")
}

private func settings(_ values: [String: TOMLValue] = [:]) throws -> Settings.Name {
    try ResolvedSettings.resolve(profile: Profile(name: "default", path: nil, values: [:]),
                                 overrides: values.map { Override(path: $0.key, value: $0.value, option: "--set") }).settings.name
}

private let utc = TimeZone(identifier: "UTC")!

private func day(_ text: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    formatter.timeZone = utc
    return formatter.date(from: text)!
}

@Suite struct FolderConventions {
    @Test func dateFirstWithUnderscoresAndCapitals() {
        let c = detect(["2026-12-03_Request_for_Information", "2025-01-15_Tax_Return", "2024-06-30_Lease_Agreement",
                        "2023-02-01_Doctor_Bill", "2026-11-11_Car_Insurance_Renewal", "2022-09-09_Passport"])
        #expect(c == NameConvention(names: 6, datePosition: .start, dateFormat: "%Y-%m-%d", dateSeparator: "_",
                                    wordSeparator: "_", capitalization: .title))
    }

    @Test func dateLastWithSpaces() {
        let c = detect(["Invoice ACME 2026-12-03", "Water bill 2026-11-02", "Rent receipt 2026-10-01",
                        "Car insurance 2026-09-15", "Phone bill 2026-08-31"])
        #expect(c == NameConvention(names: 5, datePosition: .end, dateFormat: "%Y-%m-%d", dateSeparator: " ",
                                    wordSeparator: " ", capitalization: .sentence))
    }

    @Test func otherDateFormats() {
        let german = detect(["03.12.2026 Rechnung Telekom", "01.11.2026 Kontoauszug", "15.10.2026 Brief Finanzamt",
                             "30.09.2026 Mietvertrag", "02.08.2026 Arztrechnung"])
        #expect(german.dateFormat == "%d.%m.%Y" && german.datePosition == .start && german.dateSeparator == " ")
        let compact = detect(["20261203-invoice", "20261101-statement", "20261015-letter", "20260930-lease", "20260802-bill"])
        #expect(compact.dateFormat == "%Y%m%d" && compact.dateSeparator == "-" && compact.capitalization == .lower)
        let months = detect(["2026-12 Statement", "2026-11 Statement", "2026-10 Statement", "2026-09 Statement", "2026-08 Statement"])
        #expect(months.dateFormat == "%Y-%m")
        // Month and day are told apart by the names where only one reading
        // is a date.
        let dayFirst = detect(["03-04-2026 a", "05-06-2026 b", "25-12-2026 c", "01-02-2026 d", "07-08-2026 e"])
        #expect(dayFirst.dateFormat == "%d-%m-%Y")
        let ambiguous = detect(["03-04-2026 a", "05-06-2026 b", "11-12-2026 c", "01-02-2026 d", "07-08-2026 e"])
        #expect(ambiguous.dateFormat == "%m-%d-%Y")
    }

    @Test func camelCaseAndNoDate() {
        let c = detect(["TaxReturn", "LeaseAgreement", "DoctorBill", "CarInsurance", "WaterBill", "Passport"])
        #expect(c == NameConvention(names: 6, datePosition: NameConvention.DatePosition.none, wordSeparator: "",
                                    capitalization: .title))
    }

    @Test func eachPropertyIsSettledOnItsOwn() {
        // Half the dates first, half last: the place is open, the words are not.
        let c = detect(["2026-12-03_tax_return", "2026-11-02_water_bill", "rent_receipt_2026-10-01",
                        "car_insurance_2026-09-15", "2026-08-31_phone_bill", "lease_2026-07-01"])
        #expect(c.datePosition == nil && c.dateFormat == nil)
        #expect(c.wordSeparator == "_" && c.capitalization == .lower)
    }

    @Test func fewOrFallbackNamesSettleNothing() {
        #expect(detect(["2026-12-03_A_B", "2026-12-04_C_D", "2026-12-05_E_F", "2026-12-06_G_H"]).isEmpty)
        let c = detect(["2026-12-03-10-15-22", "2026-12-03-10-17-01", "2026-12-04-08-00-00", "2026-12-05-09-30-00",
                        "2026-12-06-11-00-00", "2026-12-07-12-00-00 2", "2026-12-03_Tax_Return", "2026-11-02_Water_Bill"])
        #expect(c.names == 2 && c.isEmpty)
    }
}

@Suite struct NameAssembly {
    @Test func theFolderSetsTheForm() throws {
        let fields = NameFields(documentDate: day("2026-10-20"), scanDate: day("2026-12-03"),
                                title: "request for information from the IRS", pages: 5, profile: "default")
        let first = NameConvention(names: 34, datePosition: .start, dateFormat: "%Y-%m-%d", dateSeparator: "_",
                                   wordSeparator: "_", capitalization: .title)
        let builder = NameBuilder(settings: try settings(), timeZone: utc, convention: first)
        #expect(builder.proposal(fields) == ("2026-10-20_Request_for_Information_from_the_IRS", .folder))
        // A title printed in capitals is capitalized; an acronym among other words stays.
        var shouted = fields
        shouted.title = "SPRING SALE"
        #expect(builder.proposal(shouted).name == "2026-10-20_Spring_Sale")
        shouted.title = "IRS notice"
        #expect(builder.proposal(shouted).name == "2026-10-20_IRS_Notice")
        shouted.title = "IRS"
        #expect(builder.proposal(shouted).name == "2026-10-20_IRS")
        #expect(first.describe(example: day("2026-12-03"), builder: builder)
            == "date first as 2026-12-03, date joined by _, words joined by _, words capitalized")

        let last = NameConvention(names: 5, datePosition: .end, dateFormat: "%d.%m.%Y", dateSeparator: " ",
                                  wordSeparator: " ", capitalization: .sentence)
        let water = NameFields(documentDate: day("2026-11-02"), scanDate: day("2026-12-03"), title: "water bill",
                               pages: 1, profile: "default")
        #expect(NameBuilder(settings: try settings(), timeZone: utc, convention: last).proposal(water)
            == ("Water bill 02.11.2026", .folder))
        // CamelCase, and words cut to max_words.
        let camel = NameConvention(names: 6, datePosition: NameConvention.DatePosition.none, wordSeparator: "")
        #expect(NameBuilder(settings: try settings(["name.max_words": .integer(2)]), timeZone: utc, convention: camel)
            .proposal(water) == ("WaterBill", .folder))
        let loud = NameFields(scanDate: day("2026-12-03"), title: "WATER BILL", pages: 1, profile: "default")
        #expect(NameBuilder(settings: try settings(), timeZone: utc, convention: camel).proposal(loud).name == "WaterBill")
    }

    @Test func whatTheFolderLeavesOpenComesFromTheProfile() throws {
        let fields = NameFields(documentDate: day("2026-10-20"), scanDate: day("2026-12-03"), title: "Tax Return",
                                sender: "IRS", pages: 1, profile: "default")
        // No convention: the template as configured.
        #expect(NameBuilder(settings: try settings(), timeZone: utc).proposal(fields) == ("2026-10-20_Tax_Return", .template))
        // The folder settles only the words: the template with them.
        let words = NameConvention(names: 8, wordSeparator: "-", capitalization: .lower)
        let template = try settings(["name.template": .string("{date} {sender} {title}")])
        #expect(NameBuilder(settings: template, timeZone: utc, convention: words).proposal(fields)
            == ("2026-10-20 irs tax-return", .template))
        // The place of the date settled, its separator not.
        let place = NameConvention(names: 8, datePosition: .end)
        #expect(NameBuilder(settings: try settings(), timeZone: utc, convention: place).proposal(fields)
            == ("Tax_Return_2026-10-20", .folder))
    }

    @Test func withoutWordsTheFallbackKeepsItsOwnForm() throws {
        let fields = NameFields(scanDate: Date(timeIntervalSince1970: 1_764_756_922), pages: 1, profile: "default")
        let folder = NameConvention(names: 5, datePosition: .start, dateFormat: "%d.%m.%Y", dateSeparator: " ",
                                    wordSeparator: " ", capitalization: .upper)
        #expect(NameBuilder(settings: try settings(), timeZone: utc, convention: folder).proposal(fields)
            == ("2025-12-03-10-15-22", .fallback))
        // The document's date without a title is not enough either.
        var dated = fields
        dated.documentDate = day("2026-10-20")
        #expect(NameBuilder(settings: try settings(), timeZone: utc, convention: folder).proposal(dated).form == .fallback)
    }

    @Test func fieldsTheDocumentDoesNotSupportAreDropped() {
        let text = "RIVERTON SAVINGS BANK, N.A.\nStatement for account 12,345-678\nDecember 3, 2026\nJosé Müller"
        let fields = NameFields(scanDate: Date(), title: "Statement 12345678 for 2026 account 999",
                                sender: "Riverton Savings Bank", kind: "statement 7", pages: 1, profile: "default")
        let checked = fields.checked(against: text)
        #expect(checked.sender == "Riverton Savings Bank")
        #expect(checked.title == "Statement 12345678 for 2026 account")
        #expect(checked.kind == "statement")
        #expect(fields.with(sender: "Example Trust").checked(against: text).sender == nil)
        #expect(fields.with(sender: "Jose Muller").checked(against: text).sender == "Jose Muller")
    }
}

extension NameFields {
    fileprivate func with(sender: String) -> NameFields {
        var copy = self
        copy.sender = sender
        return copy
    }
}

@Suite struct ShoutedWords {
    /// A stand-in for the word list: ordinary words, and no acronyms.
    private let words: Set<String> = ["summary", "benefits", "renewal", "for", "of", "plan", "notice", "tax", "annual", "statement",
                                      "it", "us", "self", "service", "cobra"]
    private func unshouted(_ text: String) -> String {
        NameBuilder.unshouted(text, isWord: words.contains)
    }

    @Test func wordsInCapitalsBecomeTitleCase() {
        #expect(unshouted("SUMMARY OF BENEFITS FOR Northwind 403(b) Plan") == "Summary of Benefits for Northwind 403(b) Plan")
        #expect(unshouted("FOR THE PLAN") == "For the Plan")
        #expect(unshouted("ANNUAL STATEMENT: SELF-SERVICE") == "Annual Statement: Self-Service")
        #expect(unshouted("TAX Notice") == "Tax Notice")
    }

    @Test func acronymsAndShortWordsStay() {
        #expect(unshouted("IRS NOTICE") == "IRS Notice")
        #expect(unshouted("USPS Change of Address") == "USPS Change of Address")
        #expect(unshouted("IT Department") == "IT Department")
        #expect(unshouted("US TAX") == "US Tax")
        #expect(unshouted("Plan FOR Retirement") == "Plan for Retirement")
        // A two-letter function word changes only next to another shouted one.
        #expect(unshouted("Portland OR") == "Portland OR")
        #expect(unshouted("NOTICE OF Change") == "Notice of Change")
        #expect(unshouted("W2 401K FORM 1099") == "W2 401K FORM 1099")
        #expect(unshouted("Already Fine") == "Already Fine")
    }

    @Test func theAnswerIsResolvedWithTheWordList() {
        let request = NamingRequest(text: NamingText(text: "RENEWAL NOTICE", pages: [1]), dates: [], families: [],
                                    names: 0, examples: [], guidance: "", maxWords: 6)
        let answer = NameAnswer(["title": "RENEWAL NOTICE", "sender": "IRS"])
        let resolved = request.resolve(answer, scanDate: Date(), calendar: .current, isWord: words.contains)
        #expect(resolved.title == "Renewal Notice")
        #expect(resolved.sender == "IRS")
        #expect(request.resolve(answer, scanDate: Date(), calendar: .current).title == "RENEWAL NOTICE")
    }
}
