// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d))!
}

private let bills = [
    "2026-11-03_Water_Bill", "2026-10-02_Water_Bill", "2026-09-01_Water_Bill",
    "2026-11_Electric_PSEG_Statement", "2026-10_Electric_PSEG_Statement",
    "2026-07-04_Tax_Letter", "Lease_Agreement", "2026-08-15_Doctor_Visit", "notes",
]

@Suite struct NameFamilies {
    @Test func twoFamiliesWithTheirOwnFormatsAndSuffixes() {
        let families = NameFamily.detect(bills)
        #expect(families.map(\.skeleton) == ["{date}_Water_Bill", "{date}_Electric_PSEG_Statement"])
        #expect(families.map(\.members) == [3, 2])
        #expect(families.map(\.newest) == ["2026-11-03_Water_Bill", "2026-11_Electric_PSEG_Statement"])
        #expect(families[0].name(date: day(2026, 12, 5), calendar: utc) == "2026-12-05_Water_Bill")
        #expect(families[1].name(date: day(2026, 12, 5), calendar: utc) == "2026-12_Electric_PSEG_Statement")
    }

    @Test func namesThatDifferInMoreThanTheDateAreNoFamily() {
        #expect(NameFamily.detect(["2026-11-03_Water_Bill", "2026-10-02_Water_Bill_paid", "2026-09-01_Water_Bills",
                                   "2026-08-01_Gas_Bill"]).isEmpty)
        // Dates alone, as the fallback writes them, leave no fixed words.
        #expect(NameFamily.detect(["2026-12-03-10-15-22", "2026-12-04-11-00-00"]).isEmpty)
        // The same words with dates in two formats are two shapes, not one family.
        #expect(NameFamily.detect(["2026-11-03_Rent", "20261002_Rent"]).isEmpty)
    }

    @Test func partialDates() {
        let families = NameFamily.detect([
            "Kontoauszug März 2026", "Kontoauszug Januar 2026",
            "PSEG_nov_2025", "PSEG_dec_2025",
            "Property_Tax_2024", "Property_Tax_2025",
            "Quarterly Report 2026-Q1", "Quarterly Report 2026-Q3",
            "Brokerage 05-11-2026", "Brokerage 25-10-2026",
        ])
        func name(_ skeleton: String) -> String? {
            families.first { $0.skeleton == skeleton }?.name(date: day(2026, 12, 5), calendar: utc)
        }
        #expect(name("Kontoauszug {date}") == "Kontoauszug Dezember 2026")
        #expect(name("PSEG_{date}") == "PSEG_dec_2026")
        #expect(name("Property_Tax_{date}") == "Property_Tax_2026")
        #expect(name("Quarterly Report {date}") == "Quarterly Report 2026-Q4")
        // A member with day 25 settles that the day comes first.
        #expect(name("Brokerage {date}") == "Brokerage 05-12-2026")
        #expect(families.count == 5)
    }

    @Test func theDateMayStandInTheMiddle() {
        let families = NameFamily.detect(["Electric_2026-11_Statement", "Electric_2026-10_Statement"])
        #expect(families.first?.name(date: day(2027, 1, 2), calendar: utc) == "Electric_2027-01_Statement")
    }

    @Test func familiesAreRankedAndGuardedByTheirOwnWords() {
        let families = NameFamily.detect(bills)
        let water = families[0], electric = families[1]
        #expect(water.ownWords(among: families) == ["water", "bill"])
        let text = "PSEG Electric service statement for November 2026, amount due"
        #expect(NameFamily.ranked(families, for: text).map(\.skeleton) == [electric.skeleton, water.skeleton])
        #expect(water.isContradicted(by: text, among: families))
        #expect(!electric.isContradicted(by: text, among: families))
        // A text with no family's words contradicts none.
        #expect(!water.isContradicted(by: "Invoice for consulting", among: families))
        let letters = (0..<30).map { "kind" + String(UnicodeScalar(97 + $0 % 26)!) + String(repeating: "z", count: $0 / 26) }
        let many = letters.map { NameFamily(pieces: [.date(DateSlot([.year])), .text("_" + $0)], members: 2, newest: "",
                                            words: [$0]) }
        #expect(NameFamily.ranked(many, for: "\(letters[17]) and \(letters[3])").prefix(2).map(\.skeleton)
            == ["{date}_" + letters[3], "{date}_" + letters[17]])
        #expect(NameFamily.ranked(many, for: "").count == 10)
    }

    @Test func numbersAndMonthsVary() {
        let families = NameFamily.detect([
            "2026-09-01_Check_1051_Rent_Sep", "2026-10-01_Check_1052_Rent_Oct", "2026-10-28_Check_1053_Rent_Nov",
            "2026-09-01_Check_1054_Garage_Sep", "2026-10-02_Check_1055_Garage_Oct",
            "2026-03-15_ACME_Invoice_0031570130", "2026-04-15_ACME_Invoice_0031570977",
            "2026-05-15_ACME_Invoice_0031571502",
            "2026-02-01_Shop_Order_4417", "2026-03-09_Shop_Order_4417",
            "2026-05-02_Check_1050-1052_Rent_Summary", "2026-06-02_Check_1049_Rent_Sep_and_Oct",
        ])
        #expect(families.map(\.skeleton) == [
            "{date}_ACME_Invoice_{number}", "{date}_Check_{number}_Rent_{month}", "{date}_Check_{number}_Garage_{month}",
            "{date}_Shop_Order_4417",
        ])
        let rent = families[1]
        #expect(rent.newest == "2026-10-28_Check_1053_Rent_Nov")
        #expect(rent.name(date: day(2026, 11, 30), number: "1060", month: 12, calendar: utc)
            == "2026-11-30_Check_1060_Rent_Dec")
        #expect(rent.name(date: day(2026, 11, 30), number: "1060", calendar: utc) == "2026-11-30_Check_1060_Rent_Nov")
        #expect(rent.name(date: day(2026, 11, 30), calendar: utc) == nil)
        let invoice = families[0]
        #expect(invoice.number?.prefix == "003157")
        #expect(invoice.number?.padded == true)
        #expect(invoice.name(date: day(2026, 6, 15), number: "31572001", calendar: utc)
            == "2026-06-15_ACME_Invoice_0031572001")
    }

    @Test func numberCandidatesComeFromTheText() {
        let invoice = NameFamily.detect(["2026-03-15_ACME_Invoice_0031570130", "2026-04-15_ACME_Invoice_0031570977"])[0]
        let text = "ACME Supply\nInvoice No. 31570555\nCustomer 4471029\nPO 0099887766, total 1234.50"
        let candidates = invoice.numberCandidates(in: text)
        #expect(candidates.map(\.digits) == ["0031570555", "0099887766"])
        #expect(candidates.first?.line == "Invoice No. 31570555")
        #expect(invoice.evidentNumber(in: candidates) == "0031570555")
        let check = NameFamily.detect(["2026-09-01_Check_1051_Rent_Sep", "2026-10-01_Check_1052_Rent_Oct"])[0]
        let found = check.numberCandidates(in: "Pay to the order of ... 1058\nMemo: rent for December, 2026\n12345")
        #expect(found.map(\.digits) == ["1058"])
        // Members share only "10", which matches no candidate here: the model chooses.
        #expect(check.evidentNumber(in: check.numberCandidates(in: "1058 and 1059")) == nil)
        #expect(NameFamily.months(in: "Rent for December. Due Jan 5, may be late; Dezember") == [12, 1])
    }
}
