// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The subset of LaTeX a formula transcription uses, turned into the plain
/// Unicode a scientist would type (`ocr.refine = "math"`): Greek letters
/// and symbols as the characters `unicode-math` gives, accents as combining
/// marks, scripts of digits, signs, and parentheses as Unicode sub- and
/// superscripts and others with `_` and `^`, fractions with a slash, and
/// styles (bold, calligraphic, upright) dropped.
public enum LaTeXToUnicode {
    /// One character of the result (a base with its combining marks) and
    /// its script level: "" on the base line, "_" in a subscript, "^_" in a
    /// subscript of a superscript, and so on.
    public struct Atom: Equatable, Sendable {
        public var text: String
        public var level: String
        public init(_ text: String, _ level: String) {
            self.text = text
            self.level = level
        }
    }

    /// The parsed atoms and the commands that are not known.
    public struct Parsed: Equatable, Sendable {
        public var atoms: [Atom]
        public var unknown: [String]
        public init(atoms: [Atom], unknown: [String]) {
            self.atoms = atoms
            self.unknown = unknown
        }
    }

    /// Marks where a function name such as sin ends.
    public static let functionApplication = "\u{2061}"

    static let greek: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "varkappa": "ϰ", "lambda": "λ", "mu": "μ", "nu": "ν",
        "xi": "ξ", "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ",
        "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ",
        "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
    ]

    static let symbols: [String: String] = [
        "pm": "±", "mp": "∓", "times": "×", "cdot": "⋅", "in": "∈", "perp": "⟂", "bot": "⊥", "parallel": "∥",
        "partial": "∂", "hbar": "ℏ", "infty": "∞", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠",
        "approx": "≈", "equiv": "≡", "sim": "∼", "to": "→", "rightarrow": "→", "leftarrow": "←", "langle": "⟨",
        "rangle": "⟩", "vert": "|", "mid": "|", "lvert": "|", "rvert": "|", "Vert": "‖", "|": "‖", "nabla": "∇",
        "sum": "∑", "prod": "∏", "int": "∫", "dots": "…", "ldots": "…", "cdots": "⋯", "ell": "ℓ", "dagger": "†",
        "ast": "∗", "star": "⋆", "circ": "∘", "propto": "∝", "otimes": "⊗", "oplus": "⊕", "prime": "′", "{": "{",
        "}": "}", "%": "%", "&": "&", "#": "#", "_": "_", "wedge": "∧", "vee": "∨", "cap": "∩", "cup": "∪",
        "subset": "⊂", "forall": "∀", "exists": "∃", "emptyset": "∅", "neg": "¬", "ll": "≪", "gg": "≫", "simeq": "≃",
        "cong": "≅", "mapsto": "↦", "Rightarrow": "⇒", "leftrightarrow": "↔", "S": "§", "lbrace": "{", "rbrace": "}",
        "backslash": "\\", "setminus": "∖", "notin": "∉", "lbrack": "[", "rbrack": "]", "colon": ":", "imath": "ı",
        "jmath": "ȷ", "aleph": "ℵ", "Re": "ℜ", "Im": "ℑ", "oint": "∮", "angle": "∠", "triangle": "△", "bullet": "∙",
        "div": "÷", "lesssim": "≲", "gtrsim": "≳", "longrightarrow": "⟶", "uparrow": "↑", "downarrow": "↓",
    ]

    static let functions: Set<String> = Set(("sin cos tan cot sec csc exp log ln min max det dim lim arg sup inf tr Tr sinh cosh "
        + "tanh arcsin arccos arctan mod gcd deg ker Pr").split(separator: " ").map(String.init))

    static let accents: [String: String] = [
        "tilde": "\u{0303}", "widetilde": "\u{0303}", "hat": "\u{0302}", "widehat": "\u{0302}", "bar": "\u{0304}",
        "overline": "\u{0304}", "dot": "\u{0307}", "ddot": "\u{0308}", "vec": "\u{20D7}", "overrightarrow": "\u{20D7}",
        "check": "\u{030C}", "acute": "\u{0301}", "grave": "\u{0300}", "breve": "\u{0306}",
    ]

    /// Commands that take one argument and only style it: the argument stays.
    static let styles: Set<String> = Set(("mathrm mathbf boldsymbol bm mathcal mathit mathsf mathtt mathbb mathfrak text textrm "
        + "textit textbf operatorname mathscr pmb mathnormal textnormal textup hbox mbox").split(separator: " ").map(String.init))

    /// Blackboard letters have characters of their own.
    static let blackboard: [String: String] = ["R": "ℝ", "C": "ℂ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ"]

    /// Commands without visible output.
    static let skipped: Set<String> = Set(("rm bf it cal sf tt displaystyle textstyle scriptstyle scriptscriptstyle limits "
        + "nolimits left right big Big bigg Bigg bigl bigr Bigl Bigr biggl biggr quad qquad thinspace , ; : ! > / tiny small "
        + "normalsize nonumber").split(separator: " ").map(String.init) + [" "])

    static let subscripts: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("0123456789+−=()", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎"))
    static let superscripts: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("0123456789+−=()", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾"))

    static let relations: Set<String> = Set("=≈≡∈<>≤≥≠∝→←∼≃≅≪≫↦⇒↔∉⊂".map(String.init))
    static let binary: Set<String> = Set("+−±∓×⋅∗∘⊗⊕".map(String.init))
    static let noOperand: Set<Character> = Set("([{,=<>≤≥≈≡∈±∓+−×⋅/|").union("=≈≡∈<>≤≥≠∝→←∼≃≅≪≫↦⇒↔∉⊂")

    // MARK: Parsing

    /// The tokens: commands (`\alpha`, `\,`), braces, script marks, and
    /// single characters. White space separates and is dropped, except the
    /// spaces between words: `~`, `\ `, and white space next to a word of
    /// two letters or more (not a command), which become the token " ".
    static func tokens(_ source: String) -> [String] {
        let text = source.replacingOccurrences(of: "$", with: " ").replacingOccurrences(of: "~", with: "\\ ")
            .replacingOccurrences(of: "``", with: "“").replacingOccurrences(of: "''", with: "”")
        var out: [String] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\" {
                var j = i + 1
                while j < chars.count, chars[j].isASCII, chars[j].isLetter { j += 1 }
                if j == i + 1 {
                    // A one-character command such as \, or \{.
                    if i + 1 < chars.count {
                        out.append("\\" + String(chars[i + 1]))
                        i += 2
                    } else {
                        i += 1
                    }
                } else {
                    out.append(String(chars[i..<j]))
                    i = j
                }
            } else if c.isWhitespace {
                var j = i
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                if Self.isWord(chars, endingBefore: i) || Self.isWord(chars, startingAt: j) { out.append(" ") }
                i = j
            } else {
                out.append(String(c))
                i += 1
            }
        }
        return out
    }

    /// Letters before `end` (a period or comma after them aside) that form
    /// a word of two letters or more, not the name of a command.
    static func isWord(_ chars: [Character], endingBefore end: Int) -> Bool {
        var k = end - 1
        while k >= 0, ".,;:".contains(chars[k]) { k -= 1 }
        var count = 0
        while k >= 0, chars[k].isLetter { count += 1; k -= 1 }
        return count >= 2 && !(k >= 0 && chars[k] == "\\")
    }

    /// Letters from `start` that form a word of two letters or more.
    static func isWord(_ chars: [Character], startingAt start: Int) -> Bool {
        var k = start, count = 0
        while k < chars.count, chars[k].isLetter { count += 1; k += 1 }
        return count >= 2
    }

    private struct Parser {
        var tokens: [String]
        var index = 0
        var unknown: [String] = []

        var next: String? { index < tokens.count ? tokens[index] : nil }

        mutating func argument(_ level: String) -> [Atom] {
            next == nil ? [] : unit(level)
        }

        mutating func sequence(_ level: String, closing: Bool) -> [Atom] {
            var out: [Atom] = []
            while index < tokens.count {
                if tokens[index] == "}" {
                    index += 1
                    if closing { return out }
                    continue
                }
                out += scripted(level)
            }
            return out
        }

        mutating func scripted(_ level: String) -> [Atom] {
            let base = (next == "_" || next == "^") ? [] : unit(level)
            var sub: [Atom] = [], sup: [Atom] = []
            while let mark = next, mark == "_" || mark == "^" {
                index += 1
                if mark == "_" { sub += argument(level + mark) } else { sup += argument(level + mark) }
            }
            return base + sub + sup
        }

        mutating func unit(_ level: String) -> [Atom] {
            let token = tokens[index]
            index += 1
            if token == "{" { return sequence(level, closing: true) }
            if token == " " || token == "\\ " { return [Atom(" ", level)] }
            if token == "_" || token == "^" {
                index -= 1
                return []
            }
            if token.hasPrefix("\\") {
                let name = String(token.dropFirst())
                if let g = LaTeXToUnicode.greek[name] { return [Atom(g, level)] }
                if let s = LaTeXToUnicode.symbols[name] { return [Atom(s, level)] }
                if LaTeXToUnicode.functions.contains(name) {
                    return name.map { Atom(String($0), level) } + [Atom(LaTeXToUnicode.functionApplication, level)]
                }
                if let mark = LaTeXToUnicode.accents[name] {
                    var a = argument(level)
                    if !a.isEmpty { a[0].text += mark }
                    return a
                }
                if name == "mathbb" {
                    return argument(level).map { Atom(LaTeXToUnicode.blackboard[$0.text] ?? $0.text, $0.level) }
                }
                if LaTeXToUnicode.styles.contains(name) { return argument(level) }
                if LaTeXToUnicode.skipped.contains(name) { return [] }
                if name == "frac" || name == "dfrac" || name == "tfrac" {
                    let a = argument(level), b = argument(level)
                    func wrapped(_ g: [Atom]) -> [Atom] { g.count > 1 ? [Atom("(", level)] + g + [Atom(")", level)] : g }
                    return wrapped(a) + [Atom("/", level)] + wrapped(b)
                }
                if name == "sqrt" {
                    let a = argument(level)
                    return [Atom("√", level)] + (a.count > 1 ? [Atom("(", level)] + a + [Atom(")", level)] : a)
                }
                unknown.append(name)
                return []
            }
            if token == "-" { return [Atom("−", level)] }
            if token == "'" { return [Atom("′", level)] }
            return [Atom(token, level)]
        }
    }

    /// The atoms of `source` and the commands that are not known.
    public static func parse(_ source: String) -> Parsed {
        var parser = Parser(tokens: tokens(source))
        let atoms = parser.sequence("", closing: false)
        return Parsed(atoms: atoms, unknown: parser.unknown)
    }

    // MARK: Writing

    /// The target notation: scripts made of digits, signs, and parentheses
    /// become Unicode characters, others are written with `_` or `^`. With
    /// `spacing`, relations and binary operators on the base line get a
    /// space on each side and a comma is followed by one.
    public static func unicode(_ atoms: [Atom], spacing: Bool = true) -> String {
        var out: [String] = []
        var i = 0
        let n = atoms.count
        var openScript = false
        func last() -> Character? {
            for piece in out.reversed() {
                let trimmed = piece.trimmingCharacters(in: .whitespaces)
                if let c = trimmed.last { return c }
            }
            return nil
        }
        while i < n {
            let atom = atoms[i]
            if atom.level.isEmpty {
                i += 1
                if atom.text == functionApplication {
                    if spacing, i < n, atoms[i].level.isEmpty, atoms[i].text.first?.isLetter == true { out.append(" ") }
                    continue
                }
                if atom.text == " " {
                    out.append(" ")
                    openScript = false
                    continue
                }
                // "m_Rb R²": a marked script ends before a letter or digit.
                if openScript, let c = atom.text.first, c.isLetter || c.isNumber { out.append(" ") }
                openScript = false
                if spacing, relations.contains(atom.text) {
                    out.append(" " + atom.text + " ")
                } else if spacing, binary.contains(atom.text), let l = last(), !noOperand.contains(l) {
                    out.append(" " + atom.text + " ")
                } else if spacing, atom.text == "," {
                    out.append(", ")
                } else {
                    out.append(atom.text)
                }
                continue
            }
            // A stretch of scripted atoms, split into runs by their first mark.
            var runs: [(mark: Character, atoms: [Atom])] = []
            while i < n, let mark = atoms[i].level.first {
                var j = i
                while j < n, atoms[j].level.first == mark { j += 1 }
                runs.append((mark, atoms[i..<j].filter { $0.text != functionApplication }))
                i = j
            }
            var plain: [String] = [], marked: [String] = []
            for (mark, run) in runs where !run.isEmpty {
                let table = mark == "_" ? subscripts : superscripts
                if run.allSatisfy({ $0.level.count == 1 && $0.text.count == 1 && table[$0.text.first!] != nil }) {
                    plain.append(String(run.map { table[$0.text.first!]! }))
                } else {
                    let inner = unicode(run.map { Atom($0.text, String($0.level.dropFirst())) }, spacing: false)
                    let single = run.count == 1
                        || (inner.first.map { "([{".contains($0) } == true && inner.last.map { ")]}".contains($0) } == true)
                        || run.allSatisfy { $0.text.count == 1 && $0.text.first!.isASCII && ($0.text.first!.isLetter || $0.text.first!.isNumber) }
                    marked.append(String(mark) + (single ? inner : "(" + inner + ")"))
                }
            }
            out += plain + marked
            if let lastMarked = marked.last, let c = lastMarked.last { openScript = !")]}".contains(c) } else { openScript = false }
        }
        let joined = out.joined()
        let collapsed = joined.replacingOccurrences(of: " +", with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
    }

    /// `source` in the target notation, or nil when it holds a command that
    /// is not known.
    public static func convert(_ source: String) -> String? {
        let parsed = parse(source)
        guard parsed.unknown.isEmpty else { return nil }
        return unicode(parsed.atoms)
    }

    // MARK: Comparing

    /// Characters that stand for the same symbol in a reading.
    static let equivalent: [Character: Character] = [
        "·": "⋅", "∙": "⋅", "⊥": "⟂", "‖": "∥", "∣": "|", "∶": ":", "-": "−", "–": "−", "’": "′", "*": "∗", "~": "∼",
        "µ": "μ", "∆": "Δ", "Ω": "Ω", "ħ": "ℏ", "〈": "⟨", "〉": "⟩",
    ]
    /// The variant forms of Greek letters, for a comparison that ignores them.
    static let variants: [Character: Character] = ["φ": "ϕ", "ε": "ϵ", "ϑ": "θ", "ϱ": "ρ", "ϖ": "π", "ς": "σ", "ϰ": "κ"]

    /// The atoms in a canonical form for comparing two readings: equivalent
    /// characters made equal, function marks dropped, and optionally the
    /// variant forms folded and the accents removed.
    public static func canonical(_ atoms: [Atom], fold: Bool = false, accents: Bool = true) -> [Atom] {
        atoms.compactMap { atom in
            // By scalars: a Character would hold the base with its marks.
            let scalars = atom.text.decomposedStringWithCanonicalMapping.unicodeScalars
            guard atom.text != functionApplication, let first = scalars.first else { return nil }
            var base = Character(first)
            base = equivalent[base] ?? base
            if fold { base = variants[base] ?? base }
            var marks = String.UnicodeScalarView()
            marks.append(contentsOf: scalars.dropFirst())
            return Atom(String(base) + (accents ? String(marks) : ""), atom.level)
        }
    }

    /// The canonical characters alone, without levels.
    public static func flat(_ atoms: [Atom], fold: Bool = false, accents: Bool = true) -> String {
        canonical(atoms, fold: fold, accents: accents).map(\.text).joined()
    }
}
