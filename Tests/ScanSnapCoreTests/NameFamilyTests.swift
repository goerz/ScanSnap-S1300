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
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
}

private let bills = [
    "2026-11-03_Water_Bill", "2026-10-02_Water_Bill", "2026-09-01_Water_Bill",
    "2026-11_Electric_PSEG_Statement", "2026-10_Electric_PSEG_Statement",
    "2026-07-04_Tax_Letter", "Lease_Agreement", "2026-08-15_Doctor_Visit", "notes",
]

private extension NameFamily {
    func name(_ date: Date, folderYear: Int? = nil, _ picked: [Kind: String] = [:]) -> String? {
        name(Fill(date: date, folderYear: folderYear, picked: picked), calendar: utc)
    }
}

@Suite struct NameFamilies {
    @Test func twoFamiliesWithTheirOwnFormatsAndSuffixes() {
        let families = NameFamily.detect(bills)
        #expect(families.map(\.skeleton) == ["{date}_Water_Bill", "{date}_Electric_PSEG_Statement"])
        #expect(families.map(\.members) == [3, 2])
        #expect(families.map(\.newest) == ["2026-11-03_Water_Bill", "2026-11_Electric_PSEG_Statement"])
        #expect(families[0].name(day(2026, 12, 5)) == "2026-12-05_Water_Bill")
        #expect(families[1].name(day(2026, 12, 5)) == "2026-12_Electric_PSEG_Statement")
    }

    @Test func namesThatDifferInMoreThanTheirPartsAreNoFamily() {
        #expect(NameFamily.detect(["2026-11-03_Water_Bill", "2026-10-02_Water_Bill_paid", "2026-09-01_Water_Bills",
                                   "2026-08-01_Gas_Bill"]).isEmpty)
        // Dates alone, as the fallback writes them, leave no fixed words.
        #expect(NameFamily.detect(["2026-12-03-10-15-22", "2026-12-04-11-00-00"]).isEmpty)
        // The same words with dates in two shapes are not one family.
        #expect(NameFamily.detect(["2026-11-03_Rent", "20261002_Rent"]).isEmpty)
        // Short numbers are fixed text: _1 and _2 are two names.
        #expect(NameFamily.detect(["Scan_1", "Scan_2"]).isEmpty)
    }

    @Test func partialDates() {
        let families = NameFamily.detect([
            "Kontoauszug März 2026", "Kontoauszug Januar 2026",
            "PSEG_nov_2025", "PSEG_dec_2025",
            "Quarterly Report 2026-Q1", "Quarterly Report 2026-Q3",
            "Brokerage 05-11-2026", "Brokerage 25-10-2026",
        ])
        func name(_ skeleton: String) -> String? {
            families.first { $0.skeleton == skeleton }?.name(day(2026, 12, 5))
        }
        #expect(name("Kontoauszug {date}") == "Kontoauszug Dezember 2026")
        #expect(name("PSEG_{date}") == "PSEG_dec_2026")
        #expect(name("Quarterly Report {date}") == "Quarterly Report 2026-Q4")
        // A member with day 25 settles that the day comes first.
        #expect(name("Brokerage {date}") == "Brokerage 05-12-2026")
        #expect(families.count == 4)
    }

    @Test func theDateMayStandInTheMiddle() {
        let families = NameFamily.detect(["Electric_2026-11_Statement", "Electric_2026-10_Statement"])
        #expect(families.first?.name(day(2027, 1, 2)) == "Electric_2027-01_Statement")
    }

    @Test func numbersAndMonthsVary() {
        let families = NameFamily.detect([
            "2026-09-01_Check_1051_Rent_Sep", "2026-10-01_Check_1052_Rent_Oct", "2026-10-28_Check_1053_Rent_Nov",
            "2026-09-01_Check_1054_Garage_Aug", "2026-10-02_Check_1055_Garage_Sep",
            "2026-03-15_ACME_Invoice_0031570130", "2026-04-15_ACME_Invoice_0031570977",
            "2026-05-15_ACME_Invoice_0031571502",
            "2026-02-01_Shop_Order_4417", "2026-03-09_Shop_Order_4417",
            "2026-05-02_Check_1050-1052_Rent_Summary", "2026-06-02_Check_1049_Rent_Sep_and_Oct",
        ])
        #expect(families.map(\.skeleton) == [
            "{date}_ACME_Invoice_{number}", "{date}_Check_{number}_Rent_{month}", "{date}_Check_{number}_Garage_{month}",
            "{date}_Shop_Order_4417",
        ])
        let rent = families[1], garage = families[2], invoice = families[0]
        #expect(rent.newest == "2026-10-28_Check_1053_Rent_Nov")
        // Rent's month is not always the date's, and no table is told twice: the document gives it.
        #expect(rent.part(.month)?.rule == nil)
        #expect(rent.name(day(2026, 11, 30), [.number: "1060", .month: "12"]) == "2026-11-30_Check_1060_Rent_Dec")
        #expect(rent.name(day(2026, 11, 30), [.number: "1060"]) == nil)
        // Garage is paid for the month before, in both members: still only one member per month.
        #expect(garage.part(.month)?.rule == nil)
        #expect(invoice.part(.number)?.prefix == "003157")
        #expect(invoice.part(.number)?.padded == true)
        #expect(invoice.name(day(2026, 6, 15), [.number: "31572001"]) == "2026-06-15_ACME_Invoice_0031572001")
    }

    @Test func partsFollowRulesTheMembersShow() {
        // A made-up tree with a folder per tax year: the year behind the
        // date is the folder's, and the quarter follows the date's month.
        let names = [
            FolderName("2023-05-10_Assessment_2022", folderYear: 2022),
            FolderName("2024-06-02_Assessment_2023", folderYear: 2023),
            FolderName("2025-04-28_Assessment_2024", folderYear: 2024),
            FolderName("2024-04-10_Prepayment_Q1", folderYear: 2024),
            FolderName("2024-06-10_Prepayment_Q2", folderYear: 2024),
            FolderName("2024-09-10_Prepayment_Q3", folderYear: 2024),
            FolderName("2025-01-10_Prepayment_Q4", folderYear: 2024),
            FolderName("2025-04-10_Prepayment_Q1", folderYear: 2025),
            FolderName("2025-07-10_Prepayment_Q2", folderYear: 2025),
            FolderName("2025-09-10_Prepayment_Q3", folderYear: 2025),
            FolderName("2026-01-12_Prepayment_Q4", folderYear: 2025),
            FolderName("2026-03-01_Statement_2026-02", folderYear: 2026),
            FolderName("2026-04-01_Statement_2026-03", folderYear: 2026),
            FolderName("2025-01-15_Summary_2024", folderYear: 2025),
            FolderName("2026-01-14_Summary_2025", folderYear: 2026),
        ]
        let families = NameFamily.detect(names)
        let assessment = families.first { $0.skeleton == "{date}_Assessment_{year}" }!
        #expect(assessment.part(.year)?.rule == .folderYear(offset: 0))
        #expect(assessment.name(day(2026, 5, 4), folderYear: 2025) == "2026-05-04_Assessment_2025")
        #expect(assessment.sources == ["year from the folder's year, as in all 3 names"])
        let prepayment = families.first { $0.skeleton == "{date}_Prepayment_{quarter}" }!
        #expect(prepayment.part(.quarter)?.rule == .byMonth([4: 1, 6: 2, 7: 2, 9: 3, 1: 4]))
        #expect(prepayment.name(day(2026, 4, 9)) == "2026-04-09_Prepayment_Q1")
        // A month the members do not show leaves the quarter to the document.
        #expect(prepayment.open(.init(date: day(2026, 3, 9)), calendar: utc) == [.quarter])
        #expect(prepayment.name(day(2026, 3, 9)) == nil)
        #expect(prepayment.name(day(2026, 3, 9), [.quarter: "1"]) == "2026-03-09_Prepayment_Q1")
        // Two dates: the second is not a part, so this is no family.
        #expect(!families.contains { $0.skeleton.hasPrefix("{date}_Statement") })
        // The summary is about the year before its date.
        let summary = families.first { $0.skeleton == "{date}_Summary_{year}" }!
        #expect(summary.part(.year)?.rule == .folderYear(offset: -1))
        #expect(summary.name(day(2027, 1, 20), folderYear: 2027) == "2027-01-20_Summary_2026")
        // Without its folder's year, the date's year less one is the next rule.
        let loose = NameFamily.detect(["2025-01-15_Summary_2024", "2026-01-14_Summary_2025"])[0]
        #expect(loose.part(.year)?.rule == .dateYear(offset: -1))
    }

    @Test func aRuleNeedsTwoAgreeingAndNoneAgainst() {
        let mixed = NameFamily.detect([
            FolderName("2024-03-01_Return_2023", folderYear: 2023), FolderName("2025-03-01_Return_2024", folderYear: 2024),
            FolderName("2025-08-01_Return_2022", folderYear: 2025),
        ])[0]
        #expect(mixed.part(.year)?.rule == nil)
        #expect(mixed.name(day(2026, 3, 1), folderYear: 2025) == nil)
        #expect(mixed.name(day(2026, 3, 1), folderYear: 2025, [.year: "2025"]) == "2026-03-01_Return_2025")
    }

    @Test func familiesAreRankedAndGuardedByTheirOwnWords() {
        let families = NameFamily.detect(bills)
        let water = families[0], electric = families[1]
        #expect(water.ownWords(among: families) == ["water", "bill"])
        let text = "PSEG Electric service statement for November 2026, amount due"
        #expect(NameFamily.ranked(families, for: text).map(\.skeleton) == [electric.skeleton, water.skeleton])
        #expect(!water.isSupported(by: text, among: families, offered: families))
        #expect(electric.isSupported(by: text, among: families, offered: families))
        // No own word at all, or fewer than another family's: not supported.
        #expect(!water.isSupported(by: "Invoice for consulting", among: families, offered: families))
        #expect(!water.isSupported(by: "PSEG electric statement, water", among: families, offered: families))
        #expect(water.isSupported(by: "Water bill, electric", among: families, offered: families))
        // A tie supports neither.
        #expect(!water.isSupported(by: "Water, electric", among: families, offered: families))
        #expect(!electric.isSupported(by: "Water, electric", among: families, offered: families))
        // A family not offered does not count against it.
        #expect(water.isSupported(by: "PSEG electric statement, water", among: families, offered: [water]))
        let letters = (0..<30).map { "kind" + String(UnicodeScalar(97 + $0 % 26)!) + String(repeating: "z", count: $0 / 26) }
        let many = letters.map { NameFamily(pieces: [.date(DateSlot([.year, .literal("-"), .month])), .text("_" + $0)],
                                            members: 2, newest: "", words: [$0]) }
        #expect(NameFamily.ranked(many, for: "\(letters[17]) and \(letters[3])").prefix(2).map(\.skeleton)
            == ["{date}_" + letters[3], "{date}_" + letters[17]])
        #expect(NameFamily.ranked(many, for: "").count == 10)
    }

    @Test func candidatesComeFromTheText() {
        let invoice = NameFamily.detect(["2026-03-15_ACME_Invoice_0031570130", "2026-04-15_ACME_Invoice_0031570977"])[0]
        let text = "ACME Supply\nInvoice No. 31570555\nCustomer 4471029\nPO 0099887766, total 1234.50"
        let numbers = NameFamily.candidates(for: invoice.part(.number)!, in: text)
        // The members share "0031570": a number not beginning "003" is not one of them,
        // while the series may grow.
        #expect(numbers.map(\.value) == ["0031570555"])
        #expect(NameFamily.candidates(for: invoice.part(.number)!, in: "Invoice No. 77120458").isEmpty)
        #expect(NameFamily.candidates(for: invoice.part(.number)!, in: "Invoice No. 32501001").map(\.value) == ["0032501001"])
        #expect(numbers.first?.line == "Invoice No. 31570555")
        #expect(invoice.evidentNumber(in: numbers) == "0031570555")
        let check = NameFamily.detect(["2026-09-01_Check_1051_Rent_Sep", "2026-10-01_Check_1052_Rent_Oct"])[0]
        let found = NameFamily.candidates(for: check.part(.number)!, in: "Pay to the order of ... 1058\nMemo: rent for December, 2026\n12345")
        #expect(found.map(\.value) == ["1058"])
        #expect(check.evidentNumber(in: NameFamily.candidates(for: check.part(.number)!, in: "1058 and 1059")) == nil)
        #expect(NameFamily.candidates(for: check.part(.month)!, in: "Rent for December. Due Jan 5, may be late; Dezember")
            .map(\.value) == ["12", "1"])
        let quarter = NameFamily.Part(kind: .quarter)
        #expect(NameFamily.candidates(for: quarter, in: "Vorauszahlung für das 3. Quartal\nQ4 2026; 2nd quarter").map(\.value)
            == ["3", "4", "2"])
        let year = NameFamily.Part(kind: .year)
        #expect(NameFamily.candidates(for: year, in: "Tax year 2025, issued 03/02/2026, ref 120254").map(\.value)
            == ["2025", "2026"])
    }

    @Test func aHiddenNameMatchesItsFamily() {
        let family = NameFamily.detect(["2026-09-01_Check_1051_Rent_Sep", "2026-10-01_Check_1052_Rent_Oct"])[0]
        let match = family.matches("2026-11-02_Check_1053_Rent_Nov")
        #expect(match?.date.map { [$0.0, $0.1, $0.2] } == [2026, 11, 2])
        #expect(match?.values == [.number: 0, .month: 11])
        #expect(match?.raw == [.number: "1053", .month: "Nov"])
        #expect(family.matches("2026-11-02_Check_1053_Garage_Nov") == nil)
        #expect(family.matches("2026-11_Check_1053_Rent_Nov") == nil)
    }
}

@Suite struct FolderNameReading {
    @Test func neighboringDatedFoldersAreRead() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "folder-names-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = [
            "2019/Home/Insurance/2019-02-01_Policy_2019.pdf", "2021/Home/Insurance/2021-02-01_Policy_2021.pdf",
            "2022/Home/Insurance/2022-02-03_Policy_2022.pdf", "2022/Home/Insurance/notes.txt",
            "2023/Home/Insurance/2023-02-02_Policy_2023.pdf", "2024/Home/Other/2024-01-01_Other.pdf",
            "2025/Home/Insurance/2025-02-01_Policy_2025.pdf", "2026-01/Home/Insurance/x.pdf",
            "Archive/Home/Insurance/old.pdf",
        ]
        for file in files {
            let url = root.appending(path: file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let destination = root.appending(path: "2024/Home/Insurance")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let read = FolderNames.read(destination, extension: "pdf", neighbors: 3)
        #expect(read.folderYear == 2024)
        // The three nearest years that have the folder, newest first; 2021 is fourth.
        #expect(read.names == [FolderName("2025-02-01_Policy_2025", folderYear: 2025),
                               FolderName("2023-02-02_Policy_2023", folderYear: 2023),
                               FolderName("2022-02-03_Policy_2022", folderYear: 2022)])
        let family = NameFamily.detect(read.names)[0]
        #expect(family.part(.year)?.rule == .folderYear(offset: 0))
        #expect(family.name(.init(date: day(2024, 2, 5), folderYear: read.folderYear), calendar: utc)
            == "2024-02-05_Policy_2024")
        let plain = FolderNames.read(root.appending(path: "Archive/Home/Insurance"), extension: "pdf")
        #expect(plain.folderYear == nil)
        #expect(plain.names == [FolderName("old")])
    }
}
