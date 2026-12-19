import Foundation

/// Turns spoken numbers into digits so the privacy rules can see them:
/// "four eight two one", "char aath do ek", "चार आठ दो एक", "double four" → "4821", "44".
public enum NumberNormalizer {
    /// Words that are always numbers.
    static let strong: [String: String] = [
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7",
        "eight": "8", "nine": "9",
        "शून्य": "0", "एक": "1", "दो": "2", "तीन": "3", "चार": "4", "पांच": "5", "पाँच": "5", "छह": "6", "छः": "6",
        "छे": "6", "सात": "7", "आठ": "8", "नौ": "9",
        "आथ": "8", "आत": "8", "हाथ": "8", "हात": "8", "डो": "2", "चर": "4", "तिन": "3", "पाच": "5", "छ": "6", "साथ": "7", "नो": "9", "शुन्य": "0", "जीरो": "0",
    ]
    /// Words that are numbers only inside a secret context or a run of number words
    /// (Hindi in Latin letters, and sound-alikes the recogniser produces).
    static let weak: [String: String] = [
        "oh": "0", "shunya": "0", "sunya": "0", "ek": "1", "do": "2", "teen": "3", "tin": "3", "char": "4", "chaar": "4",
        "paanch": "5", "panch": "5", "chhe": "6", "chhah": "6", "che": "6", "chah": "6", "saat": "7", "sat": "7",
        "aath": "8", "ath": "8", "nau": "9", "no": "9",
        "for": "4", "fore": "4", "to": "2", "too": "2", "tu": "2", "ate": "8", "won": "1", "free": "3", "tree": "3",
        "sex": "6", "nein": "9",
    ]
    static let teens: [String: String] = ["ten": "10", "eleven": "11", "twelve": "12", "thirteen": "13", "fourteen": "14",
                                          "fifteen": "15", "sixteen": "16", "seventeen": "17", "eighteen": "18", "nineteen": "19"]
    static let tens: [String: String] = ["twenty": "2", "thirty": "3", "forty": "4", "fourty": "4", "fifty": "5", "sixty": "6",
                                         "seventy": "7", "eighty": "8", "ninety": "9"]
    /// English number words as Hindi dictation writes them ("सेवन थ्री वन सिक्स"). Real Hinglish says numbers in English.
    /// Keys have the nukta removed (see `devKey`). सेवन and वन are also Hindi words (intake, forest), so they are weak.
    static let devEnglishStrong: [String: String] = [
        "जीरो": "0", "जेरो": "0", "जिरो": "0", "थ्री": "3", "थ्रि": "3", "थ्रीं": "3", "फोर": "4", "फाइव": "5", "फाईव": "5", "फायव": "5",
        "सिक्स": "6", "सिक्श": "6", "नाइन": "9", "नाईन": "9", "नायन": "9",
    ]
    static let devEnglishWeak: [String: String] = ["वन": "1", "टू": "2", "सेवन": "7", "सेवेन": "7", "सैवन": "7", "एट": "8", "ऐट": "8", "एइट": "8"]
    static let devEnglishTeens: [String: String] = [
        "टेन": "10", "इलेवन": "11", "इलेवेन": "11", "ट्वेल्व": "12", "ट्वेल्वे": "12", "थर्टीन": "13", "फोर्टीन": "14", "फिफ्टीन": "15",
        "सिक्सटीन": "16", "सेवनटीन": "17", "सेवेंटीन": "17", "सेवेनटीन": "17", "एटीन": "18", "नाइनटीन": "19", "नाईनटीन": "19",
    ]
    static let devEnglishTens: [String: String] = [
        "ट्वेंटी": "2", "ट्वेन्टी": "2", "ट्वेंटि": "2", "थर्टी": "3", "फोर्टी": "4", "फिफ्टी": "5", "सिक्सटी": "6", "सेवेंटी": "7",
        "सेवनटी": "7", "सेवेन्टी": "7", "एटी": "8", "ऐटी": "8", "नाइनटी": "9", "नाईनटी": "9",
    ]
    /// Lookup key for Devanagari: canonical decomposition without the nukta, so ज़ीरो and ज़ीरो (two encodings) and जीरो match.
    static func devKey(_ s: String) -> String {
        guard hasDevanagariWord(s) else { return s }
        return String(String.UnicodeScalarView(s.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.value != 0x093C }))
    }
    static let allStrong = strong.merging(devEnglishStrong) { a, _ in a }
    static let allWeak = weak.merging(devEnglishWeak) { a, _ in a }
    static let allTeens = teens.merging(devEnglishTeens) { a, _ in a }
    static let allTens = tens.merging(devEnglishTens) { a, _ in a }

    static let devanagariDigits: [Character: Character] = [
        "०": "0", "१": "1", "२": "2", "३": "3", "४": "4", "५": "5", "६": "6", "७": "7", "८": "8", "९": "9",
    ]

    /// "पिन्चारात" → "पिन् 4 8": splits a glued Devanagari token into number words, inside a secret context only.
    static func unglue(_ token: String) -> String? {
        var rest = token
        func literalPrefix(_ s: NSString, _ p: String) -> Bool {
            s.range(of: p, options: [.anchored, .literal]).location != NSNotFound
        }
        for p in ["पिन्", "पिन"] where literalPrefix(rest as NSString, p) { rest = (rest as NSString).substring(from: (p as NSString).length) }
        var digits = [String]()
        // Vowel-initial numbers lose their vowel letter when glued: चार+आत → चारात.
        var table = strong.filter { hasDevanagariWord($0.key) }
        for (k, v) in ["ाठ": "8", "ात": "8", "ाथ": "8", "ेक": "1"] { table[k] = v }
        let words = table.keys.sorted { ($0 as NSString).length > ($1 as NSString).length }
        var ns = rest as NSString
        while ns.length > 0 {
            guard let w = words.first(where: { literalPrefix(ns, $0) }) else { return nil }
            digits.append(table[w]!)
            ns = ns.substring(from: (w as NSString).length) as NSString
        }
        return digits.count >= 2 ? digits.joined(separator: " ") : nil
    }
    static func hasDevanagariWord(_ s: String) -> Bool { s.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) } }

    /// Returns the text with number words converted and digit runs joined ("4 8 2 1" → "4821").
    public static func normalize(_ input: String, secretContext: Bool) -> String {
        var s = String(input.map { devanagariDigits[$0] ?? $0 })
        if secretContext {
            // Dictation formats spoken digits as times or with separators: "2:01" → "21", "4-8" → "48".
            s = Text.replace(s, "\\b(\\d):0(\\d)\\b", with: "$1$2")
            s = Text.replace(s, "(\\d)[:.\\-](\\d)", with: "$1$2")
            s = Text.replace(s, "(\\d):\\s+(\\d)", with: "$1$2")      // dictation's "4: 8:209" → "48209"
            s = s.split(separator: " ").map { t -> String in
                let k = String(t).trimmingCharacters(in: CharacterSet(charactersIn: ".?!।,"))
                if strong[k] == nil, hasDevanagariWord(k), let u = unglue(k) { return u }
                return String(t)
            }.joined(separator: " ")
        }
        // Keep punctuation as separate tokens so clause structure survives.
        let raw = s.replacingOccurrences(of: ",", with: " , ").replacingOccurrences(of: "-", with: " ")
        let tokens = raw.split(separator: " ").map(String.init)

        struct Tok { var text: String; var digit: String?; var isStrong: Bool }
        var toks = [Tok]()
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            let key = devKey(t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".?!।")))
            let trail = String(t.reversed().prefix { ".?!।".contains($0) }.reversed())
            if (key == "double" || key == "triple" || key == "डबल" || key == "ट्रिपल"), i + 1 < tokens.count {
                let nk = devKey(tokens[i + 1].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".?!।")))
                if let d = allStrong[nk] ?? (secretContext ? allWeak[nk] : nil) ?? (nk.allSatisfy(\.isNumber) && nk.count == 1 ? nk : nil) {
                    toks.append(Tok(text: t, digit: String(repeating: d, count: (key == "double" || key == "डबल") ? 2 : 3), isStrong: true))
                    i += 2; continue
                }
            }
            if let t10 = allTens[key] {
                var unit = "0"
                if i + 1 < tokens.count {
                    let nk = devKey(tokens[i + 1].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".?!।")))
                    // "twenty one", "ट्वेंटी वन": English units only (Hindi number words after an English tens word are a new number)
                    let isDevEnglish = devEnglishStrong[nk] != nil || devEnglishWeak[nk] != nil
                    if let u = strong[nk] ?? devEnglishStrong[nk] ?? (isDevEnglish ? devEnglishWeak[nk] : nil),
                       u.count == 1, u != "0", !hasDevanagariWord(nk) || isDevEnglish {
                        unit = u; i += 1
                    }
                }
                toks.append(Tok(text: t, digit: t10 + unit, isStrong: true)); i += 1; continue
            }
            if let tn = allTeens[key] { toks.append(Tok(text: t, digit: tn, isStrong: true)); i += 1; continue }
            if !key.isEmpty, key.allSatisfy(\.isNumber) {
                toks.append(Tok(text: t, digit: key, isStrong: true))
            } else if let d = allStrong[key] {
                toks.append(Tok(text: t, digit: d, isStrong: true))
            } else if let d = allWeak[key] {
                toks.append(Tok(text: t, digit: d, isStrong: false))
            } else if key == "," {
                toks.append(Tok(text: ",", digit: "", isStrong: true))   // commas inside "4, 8, 2, 1"
            } else {
                toks.append(Tok(text: t, digit: nil, isStrong: false))
            }
            if !trail.isEmpty, toks.last?.digit != nil { toks.append(Tok(text: trail, digit: nil, isStrong: false)) }
            i += 1
        }

        // Find runs of number-like tokens and decide whether to convert each run.
        var out = [String]()
        var j = 0
        while j < toks.count {
            guard toks[j].digit != nil, toks[j].text != "," else { out.append(toks[j].text); j += 1; continue }
            var k = j
            while k < toks.count, toks[k].digit != nil { k += 1 }
            var run = Array(toks[j..<k])
            while run.last?.text == "," { run.removeLast() }
            let numberCount = run.filter { $0.text != "," }.count
            let allStrong = run.allSatisfy(\.isStrong)
            let convert = secretContext || numberCount >= 3 || allStrong
            if convert {
                // Strong-only conversion outside a secret context keeps words like "to" and "for" as words.
                if !secretContext && numberCount < 3 && !allStrong {
                    out.append(contentsOf: run.map(\.text))
                } else {
                    out.append(run.compactMap(\.digit).joined())
                }
            } else {
                out.append(contentsOf: run.map(\.text))
            }
            if toks[j..<k].count > run.count { out.append(",") }
            j = k
        }
        return out.joined(separator: " ").replacingOccurrences(of: " ,", with: ",")
    }

    /// Digit runs in already-normalized text.
    public static func digitRuns(_ s: String) -> [String] {
        Text.all(s, "[0-9]+")
    }
}
