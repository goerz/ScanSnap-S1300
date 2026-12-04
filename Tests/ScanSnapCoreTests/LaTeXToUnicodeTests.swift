// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Testing
@testable import ScanSnapCore

@Suite struct LaTeXConversion {
    @Test(arguments: [
        // Scripts of digits, signs, and parentheses become Unicode.
        (#"\Omega_0"#, "Ω₀"), (#"R^2"#, "R²"), (#"\Phi^{(-)}"#, "Φ⁽⁻⁾"), (#"\Omega_{0}^{2}"#, "Ω₀²"),
        (#"\Delta\Phi = \Phi^{(-)} - \Phi^{(+)}"#, "ΔΦ = Φ⁽⁻⁾ − Φ⁽⁺⁾"),
        // Others are marked, in parentheses when they have several parts.
        (#"\omega_\pm"#, "ω_±"), (#"\omega_{\pm}"#, "ω_±"), (#"t_r"#, "t_r"), (#"V_{\mathrm{ring}}"#, "V_ring"),
        (#"\Phi_{W,2}"#, "Φ_(W,2)"), (#"x_{i,j}"#, "x_(i,j)"), (#"e^{-i\omega t}"#, "e^(−iωt)"),
        // Unicode scripts come first, and a space ends a marked one before a letter.
        (#"\omega^{(0)}_\pm"#, "ω⁽⁰⁾_±"), (#"m_{\mathrm{Rb}} R^2"#, "m_Rb R²"), (#"k_{\mathrm{B}} T"#, "k_B T"),
        // Letters as unicode-math gives them.
        (#"\epsilon \varepsilon \phi \varphi"#, "ϵεϕφ"), (#"\vartheta \perp \cdot \hbar"#, "ϑ⟂ ⋅ ℏ"),
        // Accents combine, and the result is NFC.
        (#"\tilde\omega"#, "ω̃"), (#"\hat{\theta}"#, "θ̂"), (#"\bar\Phi"#, "Φ̄"), (#"\dot{\phi}"#, "ϕ̇"), (#"\tilde{a}"#, "ã"),
        // Fractions, roots, functions.
        (#"\frac{a+b}{2}"#, "(a + b)/2"), (#"\frac{1}{2}"#, "1/2"), (#"\sqrt{x}"#, "√x"), (#"\sqrt{x+y}"#, "√(x + y)"),
        (#"\sin\theta"#, "sin θ"), (#"\cos(\omega t)"#, "cos(ωt)"),
        (#"a_\perp(t) = \tilde{a}_i \cdot e_\theta(\theta_0)"#, "a_⟂(t) = ã_i ⋅ e_θ(θ₀)"),
        // Styles are dropped; blackboard letters have characters of their own.
        (#"\mathbf{v}"#, "v"), (#"\mathcal{R}"#, "R"), (#"\mathbb{R}^3"#, "ℝ³"),
        // Spacing, signs, primes, brackets.
        (#"x \leq y"#, "x ≤ y"), (#"-x"#, "−x"), (#"f'(x)"#, "f′(x)"), (#"\vert\Psi(t)\rangle"#, "|Ψ(t)⟩"), (#"a, b"#, "a, b"),
        (#"\left( x \right)"#, "(x)"), (#"$x$"#, "x"),
    ])
    func converts(source: String, expected: String) {
        #expect(LaTeXToUnicode.convert(source) == expected)
    }

    @Test func unknownCommandsAreReported() {
        #expect(LaTeXToUnicode.convert(#"\foo{x}"#) == nil)
        #expect(LaTeXToUnicode.parse(#"\alpha + \bogus"#).unknown == ["bogus"])
    }

    @Test func readingsCompareByCanonicalForm() {
        let a = LaTeXToUnicode.parse(#"\varphi \cdot x"#).atoms
        let b = LaTeXToUnicode.parse(#"\phi \cdot x"#).atoms
        #expect(LaTeXToUnicode.flat(a) != LaTeXToUnicode.flat(b))
        #expect(LaTeXToUnicode.flat(a, fold: true) == LaTeXToUnicode.flat(b, fold: true))
        let hat = LaTeXToUnicode.parse(#"\hat{V}_1"#).atoms
        #expect(LaTeXToUnicode.flat(hat, accents: false) == "V1")
        #expect(LaTeXToUnicode.canonical(hat).map(\.level) == ["", "_"])
        // Look-alikes of the same symbol compare equal.
        #expect(LaTeXToUnicode.canonical([.init("·", ""), .init("µ", "")]).map(\.text) == ["⋅", "μ"])
    }
}
