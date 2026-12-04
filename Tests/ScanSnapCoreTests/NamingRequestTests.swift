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

private func page(_ lines: [String], height: Int = 3300) -> PageText {
    let step = Double(height) / Double(max(lines.count, 1))
    return PageText(width: 2550, height: height, resolution: 300, source: "test", lines: lines.enumerated().map { index, text in
        let y = step * Double(index) + 10
        let box = TextQuad(topLeft: TextPoint(100, y), topRight: TextPoint(1000, y), bottomRight: TextPoint(1000, y + 40),
                           bottomLeft: TextPoint(100, y + 40))
        return TextLine(text: text, confidence: 1, box: box, words: [TextWord(text: text, box: box)])
    })
}

@Suite struct NamingInput {
    @Test func theFirstPageThatIsNotBlankCutAtALine() {
        let long = (1...50).map { "Line \($0) of a long letter" }
        let text = NamingText.select([(page(["noise"]), true), (page(long), false), (page(["Second page"]), false)],
                                     maxCharacters: 200)
        #expect(text?.pages == [2])
        #expect(text?.text.hasPrefix("Line 1 of") == true)
        #expect(text?.text.hasSuffix("letter") == true)
        #expect((text?.text.count ?? 0) <= 200)
    }

    @Test func aCoverSheetBringsTheNextPages() {
        let text = NamingText.select([(page(["FAX"]), false), (page([]), false), (page(["To: the office"]), false),
                                      (page(["Re: the matter"]), false), (page(["More"]), false)], maxCharacters: 5000)
        #expect(text?.pages == [1, 3, 4])
        let waiting = NamingText.select([(page(["FAX"]), false), (nil, false)], maxCharacters: 5000)
        #expect(waiting?.pages == [1])
        #expect(NamingText.select([(page(["x"]), true)], maxCharacters: 5000) == nil)
    }

    @Test func datesInTheirCommonForms() {
        let dates = DateCandidate.find([(1, page([
            "Springfield, December 3, 2026", "Datum: 04.12.2026", "Due 2027-01-05 at 10:30",
            "am 7. Januar 2027 und 8 Feb 2027", "Invoice 12/09/2026", "next Monday", "Ref 2026-13-45", "Paid March 4,2027",
            "Again December 3, 2026",
        ]))], calendar: utc)
        #expect(dates.map(\.iso) == ["2026-12-03", "2026-12-04", "2027-01-05", "2027-01-07", "2027-02-08", "2026-12-09", "2027-03-04"])
        #expect(dates.first?.top == true)
        #expect(dates.last?.top == false)
        let many = DateCandidate.find([(1, page((1...20).map { "2026-01-\(String(format: "%02d", $0))" }))], calendar: utc)
        #expect(many.count == 12)
    }
}

@Suite struct PlainAnswers {
    @Test func theLineFormatToleratesASmallModel() {
        let answer = NameAnswer.parsePlain("""
        Sure! Here is the answer:

        **Title:** "Water bill for November"
        - SENDER: City Water
        kind: 'bill'
        Date: 2026-11-03
        family: #2
        Number: 2.
        title: ignored second line
        I hope this helps.
        """)
        #expect(answer["title"] == "Water bill for November")
        #expect(answer["sender"] == "City Water")
        #expect(answer["kind"] == "bill")
        #expect(answer["date"] == "2026-11-03")
        #expect(answer["family"] == "#2")
        #expect(answer["number"] == "2.")
        #expect(answer["month"] == nil)
        #expect(!answer.isComplete(asking: ["title", "month"]))
        #expect(answer.isComplete(asking: ["title", "date", "family"]))
        #expect(NameAnswer.parsePlain("nothing useful").values.isEmpty)
    }

    private let invoices = [
        "2026-03-15_ACME_Invoice_0031570130", "2026-04-15_ACME_Invoice_0031570977", "2026-05-15_ACME_Invoice_0031571502",
        "2026-06-15_ACME_Invoice_0031572040",
    ]

    private func request(_ names: [String], text: String = "ACME Supply\nInvoice No. 31570555\nDate: November 20, 2026\nfor December")
        -> NamingRequest {
        let text = NamingText(text: text, pages: [1])
        let dates = DateCandidate.find([(1, page(text.text.components(separatedBy: "\n")))], calendar: utc)
        return NamingRequest(text: text, dates: dates, families: NameFamily.detect(names), names: names.count, examples: [],
                             guidance: "", maxWords: 6)
    }

    @Test func theModelIsAskedNoFamily() {
        let request = request(invoices)
        #expect(request.keys == ["title", "sender", "kind", "date"])
        #expect(request.dateChoices == ["2026-11-20", "none"])
        #expect(request.prompt(plain: true).hasSuffix("date: <a date from the list, or none>"))
        #expect(!request.prompt(plain: false).contains("Famil") && !request.instructions.contains("family"))
    }

    @Test func theTitleIsAskedInTheDocumentsLanguageByName() {
        var request = request(invoices)
        #expect(request.instructions.contains("words, in the language of the document."))
        request.language = "English"
        #expect(request.instructions.contains("words, in English."))
    }

    @Test func aFamilyThatIsMostOfTheFolderNamesTheDocument() {
        let request = request(invoices + ["2026-08-15_Doctor_Visit"])
        #expect(request.family?.skeleton == "{date}_ACME_Invoice_{number}")
        let scan = day(2026, 12, 1)
        var answer = NameAnswer(["title": " Invoice ", "sender": "none", "date": "1."])
        var resolved = request.resolve(answer, scanDate: scan, calendar: utc)
        #expect(resolved.title == "Invoice")
        #expect(resolved.sender == nil)
        #expect(resolved.date?.iso == "2026-11-20")
        // The one number sharing the members' leading digits is taken.
        #expect(resolved.familyName == "2026-11-20_ACME_Invoice_0031570555")
        // A date not on the list is none, and the scan date stands in.
        answer["date"] = "2026-11-21"
        resolved = request.resolve(answer, scanDate: scan, calendar: utc)
        #expect(resolved.date == nil)
        #expect(resolved.familyName == "2026-12-01_ACME_Invoice_0031570555")
    }

    @Test func aFamilyAmongOtherFilesDoesNotApply() {
        // Four of six names: two thirds, below four fifths.
        let mixed = request(invoices + ["2026-08-15_Doctor_Visit", "2026-09-01_Lease"])
        #expect(mixed.family == nil)
        #expect(mixed.resolve(NameAnswer(["title": "Invoice"]), scanDate: day(2026, 12, 1), calendar: utc).familyName == nil)
        // Two members are too few, even alone.
        #expect(request(Array(invoices.prefix(2))).family == nil)
        // Two series: neither is four fifths.
        #expect(request(invoices + ["2026-11-03_Water_Bill", "2026-10-02_Water_Bill", "2026-09-01_Water_Bill"]).family == nil)
    }

    @Test func aFamilyWhosePartsAreNotInTheTextDoesNotApply() {
        let checks = ["2026-08-01_Check_1050_Rent_Aug", "2026-09-01_Check_1051_Rent_Sep", "2026-10-01_Check_1052_Rent_Oct"]
        let request = request(checks, text: "Rent for December\nDate: November 20, 2026")
        #expect(request.family != nil)
        let resolved = request.resolve(NameAnswer(["date": "2026-11-20"]), scanDate: day(2026, 12, 1), calendar: utc)
        #expect(resolved.family == nil)
        #expect(resolved.familySetAside == "a part is not in the text")
    }
}
