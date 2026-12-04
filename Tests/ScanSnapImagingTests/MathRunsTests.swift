// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ScanSnapCore
@testable import ScanSnapImaging

private let words: Set<String> = ["the", "phase", "of", "an", "arm", "noise", "on", "in", "width"]
private func isWord(_ w: String) -> Bool { words.contains(w) }

/// A white page with dark rectangles.
private func page(_ boxes: [(Int, Int, Int, Int)], width: Int = 600, height: Int = 300) -> RasterPage {
    var pixels = [UInt8](repeating: 250, count: width * height)
    for (x, y, w, h) in boxes { for yy in y..<(y + h) { for xx in x..<(x + w) { pixels[yy * width + xx] = 20 } } }
    return RasterPage(kind: .gray, width: width, height: height, resolution: 300, pixels: pixels)
}

private func line(_ words: [(String, Int, Int, Int, Int)]) -> TextLine {
    let tw = words.map { TextWord(text: $0.0, box: TextQuad(x: Double($0.1), y: Double($0.2), width: Double($0.3), height: Double($0.4))) }
    let x0 = words.map(\.1).min()!, y0 = words.map(\.2).min()!
    let x1 = words.map { $0.1 + $0.3 }.max()!, y1 = words.map { $0.2 + $0.4 }.max()!
    return TextLine(text: tw.map(\.text).joined(separator: " "), confidence: 1,
                    box: TextQuad(x: Double(x0), y: Double(y0), width: Double(x1 - x0), height: Double(y1 - y0)), words: tw)
}

@Suite struct MathRunFinding {
    @Test func wordsAndTokens() {
        #expect(MathRuns.isOrdinary("phase,", isWord: isWord))
        #expect(MathRuns.isOrdinary("interferometric", isWord: isWord))  // long: a technical term
        #expect(!MathRuns.isOrdinary("No", isWord: isWord))
        #expect(!MathRuns.isOrdinary("sin", isWord: isWord))  // a function, not a word
        #expect(!MathRuns.isOrdinary("A", isWord: isWord) && MathRuns.isOrdinary("a", isWord: isWord))
        #expect(MathRuns.isSuspect("Ψ0", isWord: isWord) && MathRuns.isSuspect("Фw", isWord: isWord))
        #expect(!MathRuns.isSuspect("[3,", isWord: isWord) && !MathRuns.isSuspect("(14)]", isWord: isWord))
        #expect(MathRuns.isPlainLatin("G(S)") && !MathRuns.isPlainLatin("∞(f)") && !MathRuns.isPlainLatin("70）"))
    }

    /// Row 1: a formula of three letters with a hat over the middle one,
    /// placed halfway down to row 2; row 2: prose Vision read. A wide gap
    /// separates a reference on row 1.
    private var layout: (RasterPage, PageText) {
        let p = page([
            (40, 40, 20, 30), (65, 50, 16, 20), (86, 40, 20, 30),  // row 1 formula
            (67, 76, 12, 5),                                         // a hat below row 1, next to its letter
            (300, 40, 20, 30), (325, 40, 20, 30),                    // row 1 reference, after a wide gap
            (40, 120, 30, 30), (75, 120, 30, 30), (110, 120, 30, 30), (150, 120, 30, 30),  // row 2
        ])
        let text = PageText(width: 600, height: 300, resolution: 300, source: "test", lines: [
            line([("No", 40, 38, 66, 34)]),
            line([("[3,", 300, 38, 22, 34), ("(14)]", 324, 38, 22, 34)]),
            line([("the", 40, 118, 64, 34), ("phase", 108, 118, 72, 34)]),
        ])
        return (p, text)
    }

    @Test func runsFollowTheInk() {
        let (p, text) = layout
        let runs = MathRuns(page: p, text: text, isWord: isWord)
        #expect(runs.runs.count == 3)
        let formula = runs.runs[0]
        #expect(formula.kind == .formula && formula.pieces.count == 4)  // the hat came along
        #expect(runs.runs[1].kind == .plain)                           // the reference
        #expect(runs.runs[2].kind == .plain && runs.runs[2].words.count == 2)
    }

    struct StandIn: MathReader {
        var answer: String
        func read(_ crop: RasterPage, as kind: MathCropKind) async -> MathReading { .text(answer) }
    }

    @Test func anAcceptedReadingReplacesVisionsWords() async {
        let (p, text) = layout
        let (refined, regions) = await MathRefiner.refine(text, gray: p, page: 1, reader: StandIn(answer: #"\alpha \hat{\beta} \gamma"#),
                                                          isWord: isWord)
        #expect(regions.count == 1 && regions[0].reason == "accepted" && regions[0].vision == "No")
        #expect(refined.plainText.contains("αβ̂γ"))
        #expect(!refined.plainText.contains("No"))
        #expect(refined.plainText.contains("the phase") && refined.plainText.contains("[3, (14)]"))
    }

    @Test func readingsAreChecked() async {
        let (p, text) = layout
        for (answer, reason) in [
            (#"\foo{x}"#, "unknown commands: \\foo"),
            (#"\alpha\beta\gamma\delta\epsilon\zeta\eta\theta\iota"#, "does not fit the ink: 9 pieces predicted, 4 found"),
            ("No", "the same letters and digits as Vision's, so Vision's text stays"),
            (#"N \times a"#, "nothing mathematical, so Vision's plain text stays"),
        ] {
            let (refined, regions) = await MathRefiner.refine(text, gray: p, page: 1, reader: StandIn(answer: answer), isWord: isWord)
            #expect(regions[0].reason == reason)
            #expect(refined.plainText.contains("No"))
        }
    }

    /// A word of Vision's stays unless a reading replaces it, also a word
    /// in another script where the reading failed.
    @Test func aFailedReadingKeepsVisionsWords() async {
        let (p, text) = layout
        var lines = text.lines
        lines[0] = line([("12AB-ネコ-3", 40, 38, 66, 34)])
        let page = PageText(width: text.width, height: text.height, resolution: text.resolution, source: text.source, lines: lines)
        let (refined, regions) = await MathRefiner.refine(page, gray: p, page: 1, reader: StandIn(answer: #"\foo{x}"#), isWord: isWord)
        #expect(regions.count == 1 && regions[0].written == nil)
        #expect(refined.lines.flatMap(\.words).map(\.text) == page.lines.flatMap(\.words).map(\.text))
    }

    @Test func aCropShowsOnlyItsRun() {
        let (p, text) = layout
        let runs = MathRuns(page: p, text: text, isWord: isWord)
        let crop = MathRefiner.crop(runs, runs.runs[0])
        // The run's ink on paper, with a margin of 12 px on each side.
        #expect(crop.pixels.contains(20) && crop.pixels.contains(250))
        #expect(crop.width == runs.runs[0].box.width + 24)
    }

    @Test func checks() {
        #expect(MathText.isAllowed("ΔΦ = Φ⁽⁻⁾ − Φ⁽⁺⁾ ⟨ψ|ℏ∂⟩ ℝ"))
        #expect(!MathText.isAllowed("Фw") && !MathText.isAllowed("百（土）"))
        #expect(MathText.predictedPieces(LaTeXToUnicode.parse(#"\hat{V}_i = j"#)) == 2 + 2 + 2 + 2)
        #expect(MathText.fits(predicted: 12, found: 10) && !MathText.fits(predicted: 20, found: 10) && MathText.fits(predicted: 40, found: 33))
        #expect(MathText.isMathematical(LaTeXToUnicode.parse("x_1")) && !MathText.isMathematical(LaTeXToUnicode.parse("G(f)")))
    }

    @Test func wordsShareTheRunsBox() {
        let words = MathRefiner.placed("ab = c", in: MathRuns.Box(x0: 0, y0: 0, x1: 60, y1: 10))
        #expect(words.map(\.text) == ["ab", "=", "c"])
        #expect(words[0].box.topLeft.x == 0 && words[1].box.topLeft.x == 30 && words[2].box.topLeft.x == 50)
    }

    /// Vision's words of a prose line, 60 px apart.
    private func prose(_ texts: [String]) -> [TextWord] {
        texts.enumerated().map { i, t in TextWord(text: t, box: TextQuad(x: Double(60 * i), y: 0, width: 50, height: 30)) }
    }

    private func merge(_ answer: String, _ vision: [String]) -> ([String]?, String) {
        let predicted = MathText.predictedPieces(LaTeXToUnicode.parse(answer.replacingOccurrences(of: "$", with: " ")))
        let run = MathRuns.Run(box: MathRuns.Box(x0: 0, y0: 0, x1: 60 * vision.count, y1: 30), pieces: Array(0..<predicted),
                               words: [], kind: .mixed, lineHeight: 30)
        let (words, reason) = MathRefiner.mixed(answer, run: run, words: prose(vision), isWord: isWord)
        return (words?.map(\.text), reason)
    }

    @Test func aMixedLineChangesOnlyItsFormulas() {
        let (words, reason) = merge(#"the phase of $\Phi_W$ in the width"#, ["the", "phase", "of", "Фw", "in", "the", "width"])
        #expect(reason == "accepted")
        #expect(words == ["the", "phase", "of", "Φ_W", "in", "the", "width"])
        // Formulas Vision missed come in between its words.
        let (inserted, _) = merge(#"the phase of $\Omega_0$ in the width"#, ["the", "phase", "of", "in", "the", "width"])
        #expect(inserted == ["the", "phase", "of", "Ω₀", "in", "the", "width"])
    }

    @Test func aMixedLineKeepsVisionsWords() {
        // An ordinary word the model reads differently stays as Vision
        // read it; more than a fifth of them, and the line is distrusted.
        let vision = ["the", "phase", "of", "Фw", "in", "the", "width"]
        #expect(merge(#"the phrase of $\Phi_W$ in the width"#, vision).0 == ["the", "phase", "of", "Φ_W", "in", "the", "width"])
        #expect(merge(#"the phrase of $\Phi_W$ in the wigdth"#, vision).1 == "differs from Vision in 2 of 6 ordinary words")
        #expect(merge("the phase of x1 in the width", ["the", "phase", "of", "x1", "in", "the", "width"]).1
            == "no mathematical difference, so Vision's words stay")
        #expect(merge(#"the phase of $\foo$"#, ["the", "phase", "of", "x"]).1 == "unknown commands: \\foo")
    }

    // The acceptance rules, each on the case that broke ordinary pages.

    private func parsed(_ s: String) -> LaTeXToUnicode.Parsed { LaTeXToUnicode.parse(s) }

    @Test func ordinaryPrintIsNotMathematics() {
        for answer in [#"1234567 - A12"#, #"\bullet"#, #"\cdot"#, "|", #"\circ"#, #"5^\circ"#.replacingOccurrences(of: "^", with: ""),
                       #"\times"#, "--", #"\ldots"#, "x'", #"\textrm{JOS\'{E}}"#, "Caf\\acute{e}"] {
            #expect(!MathText.isMathematical(parsed(answer)), "\(answer)")
        }
        for answer in [#"\Omega"#, "x_1", "R^2", #"\hat{x}"#, #"\leq"#, #"\int"#, #"\pm"#, #"\bar{P}"#] {
            #expect(MathText.isMathematical(parsed(answer)), "\(answer)")
        }
    }

    @Test func sameLettersAndDigitsKeepVisionsText() {
        // A phone number and an address line, read with a minus sign and
        // without the spaces.
        #expect(MathText.sameLettersAndDigits("123 4567-A12", parsed(#"1234567 - A12"#)))
        #expect(MathText.sameLettersAndDigits("Main St. 12", parsed(#"\mathrm{MainSt.}\,12"#)))
        #expect(MathText.sameLettersAndDigits("No", parsed("No")))
        // Scripts count: Vision's "Ri" is not R_i.
        #expect(!MathText.sameLettersAndDigits("Ri", parsed("R_i")))
        #expect(!MathText.sameLettersAndDigits("No", parsed(#"\Omega_0"#)))
    }

    @Test func inkWithoutTextNeedsALetterOfAFormula() {
        for answer in [#"\bullet"#, "x", "7", #"\perp"#, #"\int"#, #"\otimes"#, "|", #"\downarrow"#] {
            #expect(!MathText.hasLetterEvidence(parsed(answer)), "\(answer)")
        }
        for answer in [#"\psi"#, "x_1", #"\hat{H}"#, "a^2", #"\langle\psi|"#] {
            #expect(MathText.hasLetterEvidence(parsed(answer)), "\(answer)")
        }
    }

    @Test func wordSpacesStay() {
        #expect(LaTeXToUnicode.convert(#"\text{Fig.}~1"#) == "Fig. 1")
        #expect(LaTeXToUnicode.convert(#"\mathrm{Fig. 1}"#) == "Fig. 1")
        #expect(LaTeXToUnicode.convert(#"deviation of $\Omega$ from"#) == "deviation of Ω from")
        #expect(LaTeXToUnicode.convert(#"a\ b"#) == "a b")
        #expect(LaTeXToUnicode.convert("a b c") == "abc")
        #expect(LaTeXToUnicode.convert(#"\sin \theta"#) == "sin θ")
    }

    @Test func aReferenceKeepsItsRomanNumerals() {
        #expect(MathRefiner.references("[5, §ΠA]") == "[5, §IIA]")
        #expect(MathRefiner.references("§ Π") == "§ II")
        #expect(MathRefiner.references("Π_A") == "Π_A")
        #expect(MathRefiner.references("§ΠΠA") == "§IIIIA")
    }

    @Test func bulletsAndMarksAreOrdinaryPrint() {
        #expect(MathText.isOrdinaryPrint("• Item (#12345) ® 5° – x"))
        #expect(!MathText.isOrdinaryPrint("Фw") && !MathText.isOrdinaryPrint("∞(f)") && !MathText.isOrdinaryPrint("（7"))
        // A bullet read as a Greek letter or a sum leaves the rest as it was.
        #expect(MathText.sameLettersAndDigits("• (555) 123-4567", parsed(#"\phi (555) 123 - 4567"#)))
        #expect(!MathText.sameLettersAndDigits("(555) 123-4567", parsed(#"\phi (555) 123 - 4567"#)))
    }

    @Test func footnoteMarksAreNoScripts() {
        #expect(!MathText.isMathematical(parsed(#"\mathrm{Brand}^{\circ}"#)))
        #expect(!MathText.isMathematical(parsed(#"\mathrm{Note}^{**}"#)))
        #expect(!MathText.hasLetterEvidence(parsed(#"A^{\ast}"#)))
        #expect(MathText.hasLetterEvidence(parsed(#"S_{\perp}"#)) && MathText.hasLetterEvidence(parsed(#"P_{\pm}"#)))
    }

    @Test func wordsInInkWithoutTextAreSmallPrint() {
        #expect(MathText.hasWord(parsed(#"\mathrm{Terms} \; \mathrm{apply}^{2}"#)))
        #expect(!MathText.hasWord(parsed(#"\sin \theta_0"#)) && !MathText.hasWord(parsed(#"V_{\mathrm{ring}}"#)))
        #expect(!MathText.hasWord(parsed("ab_1")))
        // A letter-spaced heading is words, spaces or not.
        #expect(MathText.hasWord(parsed(#"\mathrm{~T~r~a~d~e~I~n~}^{2}"#)))
        #expect(MathText.hasWord(parsed(#"T\ r\ a"#)))
        #expect(!MathText.hasWord(parsed(#"a\ b_1"#)))
    }

    @Test func fullwidthFormsAreReplacedByAPlainReading() {
        let run = MathRuns.Run(box: MathRuns.Box(x0: 0, y0: 0, x1: 200, y1: 30), pieces: Array(0..<8), words: [],
                               kind: .formula, lineHeight: 30)
        let (written, _) = MathRefiner.accept("(2026).", run: run, vision: ["（2026）."], isWord: isWord)
        #expect(written == "(2026).")
        let (kept, reason) = MathRefiner.accept("(2026).", run: run, vision: ["(2026)."], isWord: isWord)
        #expect(kept == nil && reason.hasPrefix("the same letters and digits"))
    }

    @Test func aLoneStrokeAndInkAtTheEdgeAreNotRead() {
        // A rule alone on its line, as flat as a letter is tall; a letter
        // and its script 20 px from the left edge; and the same well inside.
        let ink = page([(150, 100, 246, 4), (20, 200, 18, 23), (40, 195, 6, 8), (300, 200, 18, 23), (320, 195, 6, 8)])
        let runs = MathRuns(page: ink, text: PageText(width: 600, height: 300, resolution: 300, source: "test", lines: []),
                            isWord: isWord).runs
        #expect(runs.count == 3)
        #expect(runs.filter { $0.kind != .plain }.map(\.box.x0) == [300])
    }

    @Test func aFormulaReadingKeepsVisionsLongWords() {
        let run = MathRuns.Run(box: MathRuns.Box(x0: 0, y0: 0, x1: 100, y1: 30), pieces: Array(0..<9), words: [],
                               kind: .formula, lineHeight: 30)
        let (written, reason) = MathRefiner.accept(#"\sum aa \; \mathrm{phase}"#, run: run, vision: ["•", "width", "phase"],
                                                   isWord: isWord)
        #expect(written == nil && reason == "Vision's word \"width\" is not in the reading")
    }

    @Test func aMixedLineKeepsItsBullet() {
        let (words, _) = merge(#"the phase of $\Phi_W$ in the width"#, ["•", "the", "phase", "of", "Фw", "in", "the", "width"])
        #expect(words?.first == "•")
    }
}
