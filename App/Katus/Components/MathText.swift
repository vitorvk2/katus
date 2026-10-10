import Foundation

/// LaTeX as local models write it (`$$3200 \times 0,15$$`, `$12\%$`), turned into readable text
/// with Unicode symbols. Not a typesetter: enough for the formulas that show up in replies.
enum MathText {
    static func readable(_ latex: String) -> String {
        var text = latex
        for spacing in ["\\displaystyle", "\\left", "\\right", "\\big", "\\Big", "\\,", "\\;", "\\!", "\\quad", "\\qquad"] {
            text = text.replacingOccurrences(of: spacing, with: spacing.hasPrefix("\\q") || spacing == "\\;" ? " " : "")
        }
        // Commands that only change the font keep their content.
        for wrapper in ["text", "mathrm", "mathbf", "textbf", "mathit", "textit", "operatorname", "mbox", "mathsf", "mathtt"] {
            text = replaceGroups(of: "\\" + wrapper, in: text, arity: 1) { $0[0] }
        }
        text = replaceGroups(of: "\\frac", in: text, arity: 2) { "\(grouped($0[0]))/\(grouped($0[1]))" }
        text = replaceGroups(of: "\\dfrac", in: text, arity: 2) { "\(grouped($0[0]))/\(grouped($0[1]))" }
        text = replaceGroups(of: "\\sqrt", in: text, arity: 1) { "√" + grouped($0[0]) }
        for (command, symbol) in symbols.sorted(by: { $0.key.count > $1.key.count }) {
            text = replacingCommand(command, with: symbol, in: text)
        }
        text = scripts(in: text, marker: "^", map: superscripts)
        text = scripts(in: text, marker: "_", map: subscripts)
        text = text.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static let symbols: [String: String] = [
        "\\times": "×", "\\cdot": "·", "\\div": "÷", "\\pm": "±", "\\mp": "∓", "\\leq": "≤", "\\le": "≤",
        "\\geq": "≥", "\\ge": "≥", "\\neq": "≠", "\\ne": "≠", "\\approx": "≈", "\\equiv": "≡", "\\sim": "∼",
        "\\infty": "∞", "\\sum": "∑", "\\prod": "∏", "\\int": "∫", "\\partial": "∂", "\\nabla": "∇",
        "\\alpha": "α", "\\beta": "β", "\\gamma": "γ", "\\Gamma": "Γ", "\\delta": "δ", "\\Delta": "Δ",
        "\\epsilon": "ε", "\\varepsilon": "ε", "\\theta": "θ", "\\lambda": "λ", "\\mu": "μ", "\\pi": "π",
        "\\Pi": "Π", "\\rho": "ρ", "\\sigma": "σ", "\\Sigma": "Σ", "\\tau": "τ", "\\phi": "φ", "\\varphi": "φ",
        "\\Phi": "Φ", "\\omega": "ω", "\\Omega": "Ω", "\\to": "→", "\\rightarrow": "→", "\\leftarrow": "←",
        "\\Rightarrow": "⇒", "\\implies": "⇒", "\\Leftrightarrow": "⇔", "\\iff": "⇔", "\\in": "∈",
        "\\notin": "∉", "\\subset": "⊂", "\\subseteq": "⊆", "\\cup": "∪", "\\cap": "∩", "\\forall": "∀",
        "\\exists": "∃", "\\ldots": "…", "\\cdots": "⋯", "\\dots": "…", "\\circ": "∘", "\\degree": "°",
        "\\%": "%", "\\$": "$", "\\{": "(", "\\}": ")", "\\_": "_", "\\#": "#", "\\&": "&",
    ]

    static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ", "x": "ˣ",
    ]
    static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎", "i": "ᵢ", "n": "ₙ", "x": "ₓ",
    ]

    /// `{a+b}` keeps parentheses so `a+b/2` does not read as something else; a single term goes bare.
    private static func grouped(_ term: String) -> String {
        let trimmed = term.trimmingCharacters(in: .whitespaces)
        return trimmed.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "," } ? trimmed : "(\(trimmed))"
    }

    /// A command, but not the start of a longer one (`\in` inside `\infty`).
    private static func replacingCommand(_ command: String, with symbol: String, in text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let range = rest.range(of: command) {
            let after = rest[range.upperBound...].first
            let isPrefix = command.last?.isLetter == true && after?.isLetter == true
            result += rest[..<range.lowerBound]
            result += isPrefix ? String(rest[range]) : symbol
            rest = rest[range.upperBound...]
        }
        return result + rest
    }

    /// `x^2`, `x^{10}`: in superscript characters when they all have one, as `^(…)` otherwise.
    private static func scripts(in text: String, marker: Character, map: [Character: Character]) -> String {
        var result = ""
        var characters = Array(text)[...]
        while let first = characters.first {
            characters = characters.dropFirst()
            guard first == marker, let next = characters.first else {
                result.append(first)
                continue
            }
            var term = ""
            if next == "{" {
                characters = characters.dropFirst()
                var depth = 1
                while let character = characters.first {
                    characters = characters.dropFirst()
                    if character == "{" { depth += 1 }
                    if character == "}" { depth -= 1; if depth == 0 { break } }
                    term.append(character)
                }
            } else {
                term = String(next)
                characters = characters.dropFirst()
            }
            let mapped = term.compactMap { map[$0] }
            result += mapped.count == term.count ? String(mapped) : "\(marker)(\(term))"
        }
        return result
    }

    /// Replaces `\command{a}{b}` with what `build` makes of its arguments.
    private static func replaceGroups(of command: String, in text: String, arity: Int, _ build: ([String]) -> String) -> String {
        var result = ""
        var rest = Substring(text)
        while let range = rest.range(of: command) {
            result += rest[..<range.lowerBound]
            var cursor = rest[range.upperBound...]
            var arguments: [String] = []
            for _ in 0..<arity {
                cursor = cursor.drop { $0 == " " }
                guard cursor.first == "{", let (argument, after) = group(cursor) else { break }
                arguments.append(argument)
                cursor = after
            }
            if arguments.count == arity {
                result += build(arguments)
                rest = cursor
            } else {
                result += rest[range]
                rest = rest[range.upperBound...]
            }
        }
        return result + rest
    }

    /// The content of the balanced `{…}` at the start of `text`, and what follows it.
    private static func group(_ text: Substring) -> (String, Substring)? {
        var depth = 0
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" {
                depth -= 1
                if depth == 0 {
                    let content = text[text.index(after: text.startIndex)..<index]
                    return (String(content), text[text.index(after: index)...])
                }
            }
            index = text.index(after: index)
        }
        return nil
    }
}
