import Foundation

/// Marks characters that belong to formulas: glyphs from math fonts, mathematical symbols, and sub- or
/// superscripts. Inline formulas are kept as drawn (moved into the translation) instead of being translated.
enum MathDetector {
    private static let mathFonts = [
        "cmmi", "cmsy", "cmex", "cmbsy", "cmmib", "msbm", "msam", "eufm", "eusm", "eurm", "rsfs", "lmmath", "math",
        "symbol", "lasy", "mathabx", "mtmi", "mtsy", "mtex", "mathematica", "euclid", "esint", "wasy", "stmary", "txsy", "pxsy", "txmi",
        "pxmi", "txex", "pxex", "rtxmi", "ntxmi", "ntxsy", "zplm", "mnsymbol", "mdput", "mdbch", "lmsy", "lmmi", "cmbrm",
        "dsrom", "bbold", "bbm", "mathdesign", "stixgeneral-italic", "xits", "fourier", "lucidanewmath",
        // Computer Modern's math fonts as Elsevier, IEEE and others name them: 51 cmmi, 59 cmr, 74 cmsy, 46 cmex.
        "advp4c4e",
    ]

    static func isMathFont(_ name: String) -> Bool {
        let lower = name.lowercased()
        return mathFonts.contains { lower.contains($0) }
    }

    static func isMathScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2200...0x22FF, 0x27C0...0x27EF, 0x2980...0x2AFF, 0x1D400...0x1D7FF, 0x2190...0x21FF, 0x2A00...0x2AFF: true
        case 0x221E, 0x2032, 0x2033, 0x00B1, 0x00D7, 0x00F7, 0x2016: true
        // Accents set over symbols (ŷ, x̃, x̄): spacing modifiers and combining marks.
        case 0x02C6...0x02DD, 0x0300...0x036F, 0x00AF, 0x00A8, 0x00B4, 0x02D9, 0x20D0...0x20FF: true
        default: false
        }
    }

    static func isGreek(_ scalar: Unicode.Scalar) -> Bool { (0x0391...0x03C9).contains(scalar.value) || (0x03D0...0x03F5).contains(scalar.value) }

    /// Function and operator names set upright in formulas.
    static let operatorNames: Set<String> = [
        "arg", "max", "min", "argmax", "argmin", "log", "ln", "lg", "exp", "sin", "cos", "tan", "tanh", "sinh", "cosh", "arctan",
        "sigmoid", "softmax", "Softmax", "lim", "sup", "inf", "det", "tr", "diag", "sgn", "mod", "Var", "Cov", "Pr", "ker", "gcd", "erf",
    ]

    /// Characters that continue a formula when they touch one: operators, digits, brackets.
    static let joiners: Set<Character> = Set("=+-−–×·*/()[]{}|^_<>0123456789'.,:;!∗")

    /// Letters the symbol fonts of older journals (Elsevier, IEEE, Springer) give for "=", "+", "(" and ")": their glyphs
    /// are named after the place they sit at, not after what they draw.
    private static let mislabelled: Set<Character> = ["¼", "þ", "ð", "Þ"]

    /// The fonts of a document that set its formulas, by what is set in them: names say little ("AdvP4C4E51",
    /// "F13"). `pages` are the characters of all its pages.
    ///
    /// - A symbol font: signs under wrong names, no words.
    /// - A font of variables: its letters stand alone, many times or right against a formula.
    /// - The upright font beside those: digits, brackets and names of functions, next to the other two.
    static func faces(in pages: [[PageChar]]) -> Set<String> {
        struct Usage {
            var letters = 0, wrong = 0
            var isSymbols = false
            var single = 0, short = 0, words = 0
            var distinct: Set<String> = []
            var beside = 0, touching = 0, pieces = 0
            var runs: Int { single + short + words }
        }
        /// Pieces of text set in one font without a break: (font, from, to).
        func pieces(_ chars: [PageChar]) -> [(font: String, from: Int, to: Int)] {
            var result: [(font: String, from: Int, to: Int)] = []
            var i = 0
            while i < chars.count {
                guard !chars[i].isSpace, !chars[i].isNewline, !chars[i].font.name.isEmpty else { i += 1; continue }
                var j = i
                while j + 1 < chars.count, !chars[j + 1].isSpace, !chars[j + 1].isNewline, chars[j + 1].font.name == chars[i].font.name { j += 1 }
                result.append((chars[i].font.name, i, j))
                i = j + 1
            }
            return result
        }
        func isLatin(_ c: PageChar) -> Bool {
            guard let ch = c.text.first, ch.isLetter, !mislabelled.contains(ch) else { return false }
            return ch.unicodeScalars.first!.value < 0x2E80
        }
        // What the running text is set in is no font of formulas, whatever is in it (Icelandic has "ð" and "þ").
        var letters: [String: Int] = [:]
        for chars in pages { for c in chars where !c.isSpace && !c.isNewline && isLatin(c) { letters[c.font.name, default: 0] += 1 } }
        let share = Double(letters.values.reduce(0, +)) * 0.1
        let textFaces = Set(letters.filter { Double($0.value) >= share }.keys)
        /// Part of a word set in more than one font (its ligatures, its small capitals), or of an abbreviation ("i.e.").
        func inWord(_ i: Int, _ j: Int, _ chars: [PageChar]) -> Bool {
            func touches(_ k: Int, _ other: Int) -> Bool {
                guard chars.indices.contains(other), isLatin(chars[other]), chars[other].font.name != chars[k].font.name,
                      textFaces.contains(chars[other].font.name) else { return false }
                return abs(chars[other].size - chars[k].size) < chars[k].size * 0.05 && abs(chars[other].baseline - chars[k].baseline) < chars[k].size * 0.05
                    && max(chars[other].rect.minX - chars[k].rect.maxX, chars[k].rect.minX - chars[other].rect.maxX) < chars[k].size * 0.1
            }
            if touches(i, i - 1) || touches(j, j + 1) { return true }
            func dotted(_ dot: Int, _ letter: Int) -> Bool {
                chars.indices.contains(dot) && chars.indices.contains(letter) && chars[dot].text == "." && isLatin(chars[letter])
                    && chars[letter].font.name == chars[i].font.name
            }
            return dotted(j + 1, j + 2) || dotted(i - 1, i - 2)
        }
        let split = pages.map(pieces)
        var usage: [String: Usage] = [:]
        // Never fonts of formulas: typewriter type (code, addresses) and fonts with Chinese characters in them.
        var excluded: Set<String> = []
        for (chars, parts) in zip(pages, split) {
            // Letters one by one with spaces between: a spaced-out heading ("a r t i c l e").
            var spelled = 0, spelledEnd = -9
            for part in parts {
                var u = usage[part.font] ?? Usage()
                u.pieces += 1
                if chars[part.from].font.isMathSymbols { u.isSymbols = true }
                if FontInfo.isTypewriter(part.font) { excluded.insert(part.font) }
                if part.from == part.to, isLatin(chars[part.from]) {
                    spelled = part.from == spelledEnd + 2 && chars[spelledEnd].font.name == part.font ? spelled + 1 : 1
                    spelledEnd = part.to
                    if spelled == 4 { u.words += 1 }
                }
                var i = part.from
                var apart = 0, apartEnd = -9
                while i <= part.to {
                    if let ch = chars[i].text.first, chars[i].text.count == 1, mislabelled.contains(ch) { u.wrong += 1 }
                    if !excluded.contains(part.font), chars[i].text.unicodeScalars.contains(where: { $0.value >= 0x2E80 && $0.value < 0xFB00 && !(0xE000...0xF8FF).contains($0.value) }) {
                        excluded.insert(part.font)
                    }
                    guard isLatin(chars[i]) else { i += 1; continue }
                    var j = i
                    // Letters far apart are not a word.
                    while j < part.to, isLatin(chars[j + 1]), chars[j + 1].rect.minX - chars[j].rect.maxX < chars[j].size * 0.15 { j += 1 }
                    let word = chars[i...j].map(\.text).joined()
                    u.letters += j - i + 1
                    if word.unicodeScalars.contains(where: { (0xFB00...0xFB06).contains($0.value) }) || inWord(i, j, chars) {
                        u.words += 1
                    } else if j == i {
                        u.single += 1
                        u.distinct.insert(word)
                        apart = apartEnd == i - 1 && chars[i].rect.minX > chars[i - 1].rect.maxX && chars[i].rect.minX - chars[i - 1].rect.maxX < chars[i].size * 0.6 ? apart + 1 : 1
                        apartEnd = i
                        if apart == 4 { u.words += 1 }
                    } else if operatorNames.contains(word) || j - i < 3 { u.short += 1 } else { u.words += 1 }
                    i = j + 1
                }
                usage[part.font] = u
            }
        }
        let others = usage.filter { !textFaces.contains($0.key) && !excluded.contains($0.key) }
        var result: Set<String> = []
        for (name, u) in others {
            if u.isSymbols || u.wrong >= 2 && u.words == 0 && u.letters <= u.wrong {
                result.insert(name)
            } else if u.single >= 6, u.distinct.count >= 2, u.words == 0, Double(u.single) >= Double(u.runs) * 0.85 {
                result.insert(name)
            }
        }
        for (chars, parts) in zip(pages, split) {
            func isFormula(_ k: Int?) -> Bool { k.map { result.contains(chars[$0].font.name) || isMathFont(chars[$0].font.name) } ?? false }
            for part in parts where !result.contains(part.font) {
                let p = previousVisible(part.from, chars), n = nextVisible(part.to, chars)
                if isFormula(p) || isFormula(n) { usage[part.font]?.beside += 1 }
                if part.from == part.to, isLatin(chars[part.from]), p == part.from - 1 && isFormula(p) || n == part.to + 1 && isFormula(n) { usage[part.font]?.touching += 1 }
            }
        }
        let hasVariables = !result.isEmpty
        for (name, _) in others where !result.contains(name) {
            guard let u = usage[name] else { continue }
            // Letters that are never words, right against a formula ("σ(w)", the only σ of a page): once is enough.
            if u.touching > 0, u.words == 0, u.short == 0 { result.insert(name) }
            if hasVariables, u.pieces >= 3, Double(u.beside) >= Double(u.pieces) * 0.6, Double(u.words) <= Double(u.runs) * 0.2 { result.insert(name) }
        }
        return result
    }

    /// Sets `isMath` on `chars` (one page, reading order). `faces` are the document's fonts of formulas (`faces(in:)`).
    static func mark(_ chars: inout [PageChar], faces: Set<String>? = nil) {
        let faces = faces ?? Self.faces(in: [chars])
        // A "math" font setting most of the page is the page's text face.
        var fontCounts: [String: Int] = [:]
        var visible = 0
        for c in chars where !c.isSpace && !c.isNewline && c.text.first?.isLetter == true {
            fontCounts[c.font.name, default: 0] += 1
            visible += 1
        }
        let textFaces = Set(fontCounts.filter { $0.value >= 200 && Double($0.value) >= Double(visible) * 0.4 }.keys)
        // Upright Greek capitals are variables ("the parameters Θ"), except where the text itself is Greek.
        let greekText = chars.reduce(0) { $0 + ($1.text.unicodeScalars.contains(where: isGreek) ? 1 : 0) } * 5 > visible
        // 1. Characters that are math by themselves.
        for i in chars.indices where !chars[i].isSpace && !chars[i].isNewline {
            let c = chars[i]
            let scalars = c.text.unicodeScalars
            if isMathFont(c.font.name) && !c.font.name.lowercased().contains("cmr") && !textFaces.contains(c.font.name) {
                chars[i].isMath = true
            } else if faces.contains(c.font.name) {
                chars[i].isMath = true
            } else if c.ink != nil {
                // Big delimiters and operators of an extension font.
                chars[i].isMath = true
            } else if scalars.contains(where: isMathScalar) {
                chars[i].isMath = true
            } else if scalars.contains(where: isGreek), c.font.isItalic || isMathFont(c.font.name) {
                chars[i].isMath = true
            } else if !greekText, c.text.count == 1, greekCapitals.contains(c.text.first!), !isUnitOrName(i, chars) {
                chars[i].isMath = true
            }
        }
        // 1b. A letter standing alone in italic type is a variable (papers set in Times use the text italic for
        //     maths): "where m is …", "(x + m, y)". "a", "A" and "I" are words too, so they need maths beside them.
        for i in chars.indices where !chars[i].isMath && chars[i].font.isItalic && chars[i].text.count == 1
            && chars[i].text.first!.isLetter && !chars[i].isSpace && !chars[i].isNewline {
            let before = i > 0 ? chars[i - 1] : nil, after = i + 1 < chars.count ? chars[i + 1] : nil
            func separate(_ o: PageChar?) -> Bool {
                guard let o else { return true }
                return o.isSpace || o.isNewline || o.isMath || (o.text.count == 1 && "()[]{},.;:=+−-<>|/".contains(o.text.first!))
            }
            guard separate(before), separate(after) else { continue }
            // Abbreviations in italics ("e.g.", "i.e.", "et al.") are words.
            if after?.text == ".", i + 2 < chars.count, chars[i + 2].text.first?.isLetter == true { continue }
            if before?.text == ".", i >= 2, chars[i - 2].text.first?.isLetter == true { continue }
            if !["a", "A", "I"].contains(chars[i].text) {
                chars[i].isMath = true
            } else {
                let p = previousVisible(i, chars), n = nextVisible(i, chars)
                let operators: Set<Character> = Set("=+−-<>×·")
                if [p, n].contains(where: { $0.map { chars[$0].isMath || (chars[$0].text.count == 1 && operators.contains(chars[$0].text.first!)) } ?? false }) {
                    chars[i].isMath = true
                }
            }
        }
        // 1c. Operator names set in roman ("arg max", "exp", "softmax") are maths when maths or an argument list
        //     is next to them.
        var w = 0
        while w < chars.count {
            guard !chars[w].isSpace, !chars[w].isNewline, chars[w].text.first?.isLetter == true else { w += 1; continue }
            var e = w
            while e + 1 < chars.count, !chars[e + 1].isSpace, !chars[e + 1].isNewline, chars[e + 1].text.first?.isLetter == true,
                  !chars[e + 1].isMath { e += 1 }
            let word = chars[w...e].map(\.text).joined()
            if operatorNames.contains(word), chars[w...e].allSatisfy({ !$0.isMath }) {
                let p = previousVisible(w, chars), n = nextVisible(e, chars)
                let nextIsArgument = n.map { chars[$0].text == "(" || chars[$0].text == "[" } ?? false
                if p.map({ chars[$0].isMath }) == true || n.map({ chars[$0].isMath }) == true || nextIsArgument {
                    for k in w...e { chars[k].isMath = true }
                }
            }
            w = e + 1
        }
        // 2. Sub- and superscripts: smaller and off the baseline of the text around them.
        for i in chars.indices where !chars[i].isSpace && !chars[i].isNewline && !chars[i].isMath && chars[i].run != nil {
            guard let host = neighbour(of: i, in: chars) else { continue }
            let c = chars[i]
            if c.size < host.size * 0.82, abs(c.baseline - host.baseline) > host.size * 0.12 {
                chars[i].isMath = true
            }
        }
        // 3. Grow formulas over touching operators and digits, and over spaces between two formula parts.
        var changed = true
        var passes = 0
        while changed && passes < 4 {
            changed = false
            passes += 1
            for i in chars.indices where !chars[i].isMath && !chars[i].isNewline {
                let prev = previousVisible(i, chars), next = nextVisible(i, chars)
                if chars[i].isSpace {
                    if let p = prev, let n = next, chars[p].isMath, chars[n].isMath, chars[n].rect.minX - chars[p].rect.maxX < chars[p].size * 0.9 {
                        chars[i].isMath = true
                        changed = true
                    }
                    continue
                }
                guard let ch = chars[i].text.first, joiners.contains(ch), chars[i].text.count == 1 else { continue }
                let touchesPrev = prev.map { $0 == i - 1 && chars[$0].isMath } ?? false
                let touchesNext = next.map { $0 == i + 1 && chars[$0].isMath } ?? false
                // Sentence punctuation after a formula stays text.
                if ".,:;!".contains(ch), !touchesNext { continue }
                if touchesPrev || touchesNext {
                    chars[i].isMath = true
                    changed = true
                }
            }
        }
        takeNumbers(&chars)
        // 4. A lone italic letter between text is a variable only when a math font says so; drop single
        //    math-marked spaces at the edges of formulas.
        for i in chars.indices where chars[i].isMath && chars[i].isSpace {
            let p = previousVisible(i, chars), n = nextVisible(i, chars)
            if !(p.map { chars[$0].isMath } ?? false) || !(n.map { chars[$0].isMath } ?? false) { chars[i].isMath = false }
        }
    }

    private static let greekCapitals: Set<Character> = Set("ΓΔΘΛΞΠΣΦΨΩ")

    /// "10 kΩ" and "ΔF508" are a unit and a name, not a formula.
    private static func isUnitOrName(_ i: Int, _ chars: [PageChar]) -> Bool {
        func isLetterOrDigit(_ k: Int) -> Bool {
            guard chars.indices.contains(k), !chars[k].isSpace, !chars[k].isNewline, let u = chars[k].text.unicodeScalars.first else { return false }
            return u.isASCII && (u.properties.isAlphabetic || (48...57).contains(u.value))
        }
        if chars[i].text == "Ω", isLetterOrDigit(i - 1) { return true }
        return isLetterOrDigit(i + 1) && isLetterOrDigit(i + 2) && !chars[i + 1].isMath && !chars[i + 2].isMath
    }

    /// Numbers around a sign or after a relation belong to the formula, spaces and all: "3 × 3", "σ = 8". Sent apart,
    /// a translator writes the sign itself and the formula is left over.
    private static func takeNumbers(_ chars: inout [PageChar]) {
        /// The number starting (or ending) at `i`: up to where, going by `step`; nil when it is part of a word.
        func number(_ i: Int, _ step: Int) -> Int? {
            func isDigit(_ k: Int) -> Bool { chars.indices.contains(k) && chars[k].text.count == 1 && ("0"..."9").contains(chars[k].text) }
            var first = i
            if step > 0, chars.indices.contains(i), ["-", "−", "."].contains(chars[i].text) { first += 1 }
            guard isDigit(first) else { return nil }
            var k = first
            while isDigit(k + step) || (chars.indices.contains(k + step) && [".", ","].contains(chars[k + step].text) && isDigit(k + 2 * step)) { k += step }
            let beyond = k + step
            if chars.indices.contains(beyond), step > 0, chars[beyond].text == "%" { return beyond }
            if chars.indices.contains(beyond), !chars[beyond].isSpace, !chars[beyond].isNewline, !chars[beyond].isMath,
               chars[beyond].text.first?.isLetter == true || chars[beyond].text == "-" { return nil }
            return k
        }
        /// A letter by itself, whatever it is set in: beside a relation it is a variable ("X ∈ …" with a bold X).
        func isVariable(_ k: Int) -> Bool {
            func stands(_ o: Int) -> Bool {
                guard chars.indices.contains(o), !chars[o].isSpace, !chars[o].isNewline else { return true }
                return chars[o].isMath || chars[o].text.count == 1 && "()[]{},;:|=<>".contains(chars[o].text)
            }
            return chars[k].text.count == 1 && chars[k].text.unicodeScalars.first!.isASCII && chars[k].text.first!.isLetter && stands(k - 1) && stands(k + 1)
        }
        let signs: Set<String> = ["×", "∗", "±", "·"]
        let relations: Set<String> = ["=", "<", ">", "≤", "≥", "≈", "∼", "≠", "∈", "∉", "⊂", "⊆", "→"]
        for _ in 0..<3 {
            for i in chars.indices {
                let isSign = signs.contains(chars[i].text)
                guard isSign || relations.contains(chars[i].text), let p = previousVisible(i, chars), let n = nextVisible(i, chars),
                      i - p <= 2, n - i <= 2 else { continue }
                if isSign {
                    guard let from = chars[p].isMath || isVariable(p) ? p : number(p, -1), let to = chars[n].isMath || isVariable(n) ? n : number(n, 1) else { continue }
                    for k in from...to { chars[k].isMath = true }
                } else if chars[p].isMath || isVariable(p), let to = chars[n].isMath || isVariable(n) ? n : number(n, 1) {
                    for k in p...to { chars[k].isMath = true }
                }
            }
        }
    }

    private static func previousVisible(_ i: Int, _ chars: [PageChar]) -> Int? {
        var j = i - 1
        while j >= 0 {
            if chars[j].isNewline { return nil }
            if !chars[j].isSpace { return j }
            j -= 1
        }
        return nil
    }

    private static func nextVisible(_ i: Int, _ chars: [PageChar]) -> Int? {
        var j = i + 1
        while j < chars.count {
            if chars[j].isNewline { return nil }
            if !chars[j].isSpace { return j }
            j += 1
        }
        return nil
    }

    /// The nearest full-size character on the same line, to compare sizes and baselines with.
    private static func neighbour(of i: Int, in chars: [PageChar]) -> PageChar? {
        let c = chars[i]
        // Only on the same line: stop at line breaks.
        for step in [-1, 1] {
            var j = i + step
            var seen = 0
            while j >= 0, j < chars.count, seen < 6 {
                let o = chars[j]
                if o.isNewline { break }
                j += step
                if o.isSpace || o.isRotated || o.run == nil { continue }
                seen += 1
                if abs(o.baseline - c.baseline) > o.size * 0.7 || abs(o.rect.minX - c.rect.minX) > o.size * 8 { continue }
                // Not a drop cap: far bigger than any script's base.
                if o.size >= c.size * 1.15, o.size <= c.size * 2.2 { return o }
            }
        }
        return nil
    }
}
