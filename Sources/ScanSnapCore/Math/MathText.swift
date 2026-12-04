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

    /// Whether a reading holds something mathematical: a Greek letter, a
    /// symbol, a sub- or superscript, or an accent.
    public static func isMathematical(_ parsed: LaTeXToUnicode.Parsed) -> Bool {
        parsed.atoms.contains { atom in
            if !atom.level.isEmpty { return true }
            if atom.text == LaTeXToUnicode.functionApplication { return false }
            return atom.text.unicodeScalars.contains { s in
                let v = s.value
                return (0x300...0x36F).contains(v) || (0x370...0x3FF).contains(v) || (0x20D0...0x20FF).contains(v)
                    || v >= 0x2100 || "±×÷·=<>|".unicodeScalars.contains(s)
            }
        }
    }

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
