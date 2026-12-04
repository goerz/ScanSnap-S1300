// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// Checks on a converted reading (spec §3, "What is accepted").
public enum MathText {
    /// Whether every character may stand in a formula on a Latin-script
    /// page: Latin with its accented letters, Greek, the combining marks,
    /// super- and subscripts, letterlike symbols, arrows, mathematical
    /// operators and symbols, technical brackets, and general punctuation.
    /// Other scripts, private-use and control characters are not.
    public static func isAllowed(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { s in
            let v = s.value
            if s.properties.generalCategory == .control || s.properties.generalCategory == .privateUse { return false }
            return v < 0x250                          // ASCII, Latin-1, Latin Extended A and B
                || (0x300...0x36F).contains(v)        // combining marks
                || (0x370...0x3FF).contains(v)        // Greek and Coptic
                || (0x1E00...0x1EFF).contains(v)      // Latin Extended Additional
                || (0x2000...0x206F).contains(v)      // general punctuation
                || (0x2070...0x209F).contains(v)      // super- and subscripts
                || (0x20D0...0x20FF).contains(v)      // combining marks for symbols
                || (0x2100...0x214F).contains(v)      // letterlike symbols
                || (0x2190...0x21FF).contains(v)      // arrows
                || (0x2200...0x22FF).contains(v)      // mathematical operators
                || (0x2300...0x23FF).contains(v)      // miscellaneous technical
                || (0x25A0...0x25FF).contains(v)      // geometric shapes
                || (0x27C0...0x27EF).contains(v)      // miscellaneous mathematical symbols A
                || (0x27F0...0x27FF).contains(v)      // supplemental arrows A
                || (0x2980...0x29FF).contains(v)      // miscellaneous mathematical symbols B
                || (0x2A00...0x2AFF).contains(v)      // supplemental mathematical operators
        }
    }

    /// Whether a reading holds something mathematical (spec §3): a Greek
    /// letter, a subscript or superscript, a mathematical accent on a
    /// single letter, or a symbol that ordinary print does not use. Not
    /// enough by themselves: ASCII, the minus sign, dots and bullets, |, ∘
    /// and °, ×, dashes, the ellipsis, a prime, and the symbols of ordinary
    /// print (™, №, ■). An accented letter in a word of three letters or
    /// more is spelling, as in a name.
    public static func isMathematical(_ parsed: LaTeXToUnicode.Parsed) -> Bool {
        let atoms = parsed.atoms.filter { $0.text != LaTeXToUnicode.functionApplication }
        return atoms.indices.contains { k in
            let atom = atoms[k]
            if !atom.level.isEmpty, atom.text.unicodeScalars.contains(where: isScriptEvidence) { return true }
            let scalars = Array(atom.text.decomposedStringWithCanonicalMapping.unicodeScalars)
            guard let base = scalars.first else { return false }
            if isGreek(base) { return true }
            if isAccented(atoms, k) { return true }
            return scalars.contains(where: isMathSymbol)
        }
    }

    /// Whether a reading of ink that Vision found no text in holds a
    /// letter with evidence of mathematics: a Greek letter, or a letter
    /// with a subscript, a superscript, or an accent. A lone symbol, a
    /// plain letter, or a digit is not enough: logos, bullets, rules, and
    /// pictures read as such.
    public static func hasLetterEvidence(_ parsed: LaTeXToUnicode.Parsed) -> Bool {
        let atoms = parsed.atoms.filter { $0.text != LaTeXToUnicode.functionApplication && !$0.text.allSatisfy(\.isWhitespace) }
        return atoms.indices.contains { k in
            let scalars = Array(atoms[k].text.decomposedStringWithCanonicalMapping.unicodeScalars)
            guard let base = scalars.first else { return false }
            if isGreek(base) { return true }
            guard base.properties.isAlphabetic else { return false }
            // An accent on a letter that stands alone (x̂, L̂): accents on
            // letters of a word are ink of logos as often.
            if isAccented(atoms, k, within: 2) { return true }
            // A letter with a script that is more than a footnote mark.
            var j = k + 1
            while j < atoms.count, atoms[j].level.count > atoms[k].level.count {
                if atoms[j].text.unicodeScalars.contains(where: isScriptEvidence) { return true }
                j += 1
            }
            return false
        }
    }

    /// Whether a reading of ink Vision found no text in is prose: a word
    /// of three Latin letters or more on the base line (not a function
    /// name). Vision skips small or stylized print too. Spaces do not end a
    /// word, so that a letter-spaced heading (`T r a d e`) is one.
    public static func hasWord(_ parsed: LaTeXToUnicode.Parsed) -> Bool {
        let atoms = parsed.atoms.filter { !($0.level.isEmpty && !$0.text.isEmpty && $0.text.allSatisfy(\.isWhitespace)) }
        func isLetter(_ k: Int) -> Bool {
            k < atoms.count && atoms[k].level.isEmpty && atoms[k].text.count == 1 && atoms[k].text.unicodeScalars.first.map {
                $0.properties.isAlphabetic && ($0.value < 0x250 || (0x1E00...0x1EFF).contains($0.value))
            } == true
        }
        var run = 0
        for k in atoms.indices {
            guard isLetter(k) else {
                run = 0
                continue
            }
            run += 1
            let next = k + 1 < atoms.count ? atoms[k + 1].text : ""
            if run >= 3, next != LaTeXToUnicode.functionApplication, !isLetter(k + 1) { return true }
        }
        return false
    }

    /// A character that makes a subscript or superscript mathematics: a
    /// letter, a digit, a sign, or a mathematical symbol; not a footnote
    /// mark (∗, *, †, ‡, °, ∘).
    static func isScriptEvidence(_ s: Unicode.Scalar) -> Bool {
        if "∗*†‡°∘".unicodeScalars.contains(s) { return false }
        return s.properties.isAlphabetic || s.properties.numericType != nil || "+−-±∓=′".unicodeScalars.contains(s) || isMathSymbol(s)
    }

    /// Whether Vision's text is ordinary print: Latin letters, digits,
    /// punctuation, and the symbols of ordinary print (bullets, ®, °). Not
    /// ordinary are other scripts (Cyrillic, CJK, fullwidth forms), Greek,
    /// and mathematical symbols: what Vision makes of formulas.
    public static func isOrdinaryPrint(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { s in
            let v = s.value
            if (0xFF00...0xFFEF).contains(v) || isGreek(s) || isMathSymbol(s) { return false }
            if s.properties.isAlphabetic { return v < 0x250 || (0x1E00...0x1EFF).contains(v) }
            return true
        }
    }

    /// Whether `vision` has the same letters and digits as the reading:
    /// case, spaces, punctuation, and symbols aside, but scripts counted
    /// with all their characters.
    /// Then Vision's text stays (a phone number, an address, a code).
    public static func sameLettersAndDigits(_ vision: String, _ parsed: LaTeXToUnicode.Parsed) -> Bool {
        func key(_ text: String, level: String = "") -> String {
            var out = ""
            for s in text.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars {
                // In a script, every character counts (P_± is not P‡).
                if s.properties.isAlphabetic || s.properties.numericType != nil || (!level.isEmpty && !s.properties.isWhitespace) {
                    out += level + String(s)
                } else if (0x300...0x36F).contains(s.value) || (0x20D0...0x20FF).contains(s.value) {
                    out.unicodeScalars.append(s)
                }
            }
            return out
        }
        let reading = parsed.atoms.filter { $0.text != LaTeXToUnicode.functionApplication }
            .map { key($0.text, level: $0.level) }.joined()
        guard !reading.isEmpty else { return false }
        if key(vision) == reading { return true }
        // A bullet may come back as any one character (φ, ∑), and a dash
        // as a minus sign. Other marks may be a misread formula (& for K̂).
        let marks = Set("•◦▪▫●○■□·∙‣⁃–-—".unicodeScalars)
        guard vision.unicodeScalars.contains(where: { marks.contains($0) }) else { return false }
        var pattern = "^"
        let parts = vision.unicodeScalars.split(omittingEmptySubsequences: false, whereSeparator: { marks.contains($0) })
        for (index, part) in parts.enumerated() {
            if index > 0 { pattern += ".?" }
            pattern += NSRegularExpression.escapedPattern(for: key(String(String.UnicodeScalarView(part))))
        }
        return reading.range(of: pattern + "$", options: .regularExpression) != nil
    }

    static func isGreek(_ s: Unicode.Scalar) -> Bool {
        (0x391...0x3FF).contains(s.value) || (0x1F00...0x1FFF).contains(s.value)
    }

    /// A letter with an accent that is not part of a word of `limit`
    /// letters or more.
    static func isAccented(_ atoms: [LaTeXToUnicode.Atom], _ k: Int, within limit: Int = 3) -> Bool {
        let scalars = Array(atoms[k].text.decomposedStringWithCanonicalMapping.unicodeScalars)
        guard let base = scalars.first, base.properties.isAlphabetic,
              scalars.dropFirst().contains(where: { (0x300...0x36F).contains($0.value) || (0x20D0...0x20FF).contains($0.value) })
        else { return false }
        func isLetter(_ i: Int) -> Bool {
            atoms[i].level == atoms[k].level && atoms[i].text.unicodeScalars.first?.properties.isAlphabetic == true
                && !isGreek(atoms[i].text.unicodeScalars.first!)
        }
        var length = 1
        var i = k - 1
        while i >= 0, isLetter(i) { length += 1; i -= 1 }
        i = k + 1
        while i < atoms.count, isLetter(i) { length += 1; i += 1 }
        return length < limit
    }

    /// Symbols of mathematics that ordinary print does not use.
    static func isMathSymbol(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        if "±÷¬".unicodeScalars.contains(s) { return true }
        guard v >= 0x2100 else { return false }
        if ordinarySymbols.contains(s) { return false }
        if (0x25A0...0x25FF).contains(v) { return false }  // geometric shapes: bullets and boxes
        return true
    }

    static let ordinarySymbols = Set("−∙⋅∘•·℃℉℅№℗℠™℮⌀".unicodeScalars)

    /// Characters printed as two pieces of ink, or three.
    static let twoPieces: Set<Character> = ["i", "j", "=", ":", ";", "!", "?", "≈", "ä", "ö", "ü", "≤", "≥", "≡", "%", "ȷ"]
    static let threePieces: Set<Character> = ["÷", "≡"]
    /// Characters with no ink of their own.
    static let noInk: Set<Character> = [" "]

    /// The number of separate pieces of ink a reading predicts: one per
    /// character, two for i, j, the equals sign, and the like, one more
    /// per accent.
    public static func predictedPieces(_ parsed: LaTeXToUnicode.Parsed) -> Int {
        var count = 0
        for atom in parsed.atoms where atom.text != LaTeXToUnicode.functionApplication {
            let scalars = atom.text.decomposedStringWithCanonicalMapping.unicodeScalars
            guard let first = scalars.first else { continue }
            let base = Character(first)
            if noInk.contains(base) { continue }
            count += threePieces.contains(base) ? 3 : twoPieces.contains(base) ? 2 : 1
            for mark in scalars.dropFirst() { count += mark.value == 0x308 ? 2 : 1 }
        }
        return count
    }

    /// Whether a prediction fits the pieces found: they may differ by at
    /// most 3, or 30 percent where that is more.
    public static func fits(predicted: Int, found: Int) -> Bool {
        abs(predicted - found) <= max(3, Int((0.3 * Double(found)).rounded()))
    }
}
