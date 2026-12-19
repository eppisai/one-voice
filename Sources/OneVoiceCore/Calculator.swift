import Foundation

/// Exact answers for arithmetic and common unit conversions, so a small model never guesses numbers.
public enum Calculator {
    static func fmt(_ x: Double) -> String {
        if abs(x - x.rounded()) < 1e-9 { return String(Int(x.rounded())) }
        return String(format: "%.2f", x).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    static func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: "")) }

    public static func answer(_ raw: String, lang: ReplyLang) -> String? {
        var t = NumberNormalizer.normalize(raw, secretContext: false).lowercased()
        // R-c: Hindi and Hinglish number words in sums ("दो सौ का पचास प्रतिशत", "sau ka athaarah percent").
        let hiNums: [(String, Int)] = [("ग्यारह", 11), ("बारह", 12), ("तेरह", 13), ("चौदह", 14), ("पंद्रह", 15), ("सोलह", 16), ("सत्रह", 17), ("अठारह", 18), ("उन्नीस", 19),
            ("बीस", 20), ("पच्चीस", 25), ("तीस", 30), ("चालीस", 40), ("पचास", 50), ("साठ", 60), ("सत्तर", 70), ("अस्सी", 80), ("नब्बे", 90), ("दस", 10),
            ("gyarah", 11), ("barah", 12), ("baarah", 12), ("terah", 13), ("chaudah", 14), ("pandrah", 15), ("solah", 16), ("satrah", 17), ("atharah", 18), ("athaarah", 18), ("atthaarah", 18),
            ("unnees", 19), ("bees", 20), ("pachees", 25), ("pachchees", 25), ("tees", 30), ("chalees", 40), ("chaalis", 40), ("pachaas", 50), ("pachas", 50), ("sattar", 70), ("assi", 80), ("nabbe", 90)]
        if Text.matches(t, "%|percent|pratishat|प्रतिशत|plus|minus|times|guna|jama|divided|कितना|kitna") {
            for (w, v) in hiNums { t = Text.replace(t, "(^|\\s)\(w)(?=\\s|$|[?.,।])", with: "$1\(v)") }
            t = Text.replace(t, "(^|\\s)(sau|सौ)(?=\\s|$)", with: "$1100")
            t = Text.replace(t, "(\\d+)\\s+100\\b", with: "$1__H")       // "2 सौ" → 200
            if let m = groups(t, "(\\d+)__H"), let a = Int(m[0]) { t = Text.replace(t, "\\d+__H", with: String(a * 100)) }
        }
        // Hinglish and Hindi counts before a day or time unit ("das din baad", "saadhe teen ghante", "दस दिन बाद").
        let counts: [String: String] = ["ek": "1", "do": "2", "teen": "3", "char": "4", "chaar": "4", "paanch": "5", "panch": "5", "chhe": "6",
            "chhah": "6", "saat": "7", "aath": "8", "nau": "9", "das": "10", "dus": "10", "gyarah": "11", "barah": "12", "baarah": "12",
            "pandrah": "15", "bees": "20", "tees": "30", "chalis": "40", "chaalis": "40", "pachas": "50", "pachaas": "50",
            "दस": "10", "ग्यारह": "11", "बारह": "12", "पंद्रह": "15", "बीस": "20", "तीस": "30", "चालीस": "40", "पचास": "50"]
        for (w, d) in counts where Text.matches(t, "(^|\\s)\(w)\\s+(din|dino|days?|ghante|ghanta|hours?|minute|minutes|mins?|दिन|घंटे|घंटा|मिनट)\\b") {
            t = Text.replace(t, "(^|\\s)\(w)(\\s+(?:din|dino|days?|ghante|ghanta|hours?|minute|minutes|mins?|दिन|घंटे|घंटा|मिनट)\\b)", with: "$1\(d)$2")
        }
        let n = "([0-9][0-9,]*(?:\\.[0-9]+)?)"
        func say(_ en: String, _ hi: String, _ hg: String) -> String { L.pick(lang, en, hi, hg) }
        if let d = dayAfter(t, lang: lang) { return d }
        if let c = clockAfter(t, lang: lang) { return c }

        // 18% of 4500 / 4500 ka 18 percent
        if let m = groups(t, "\(n)\\s*(?:%|percent|per cent|pratishat|प्रतिशत)\\s*(?:of|ka|ki|का|की)\\s*(?:₹|rs\\.?|rupees)?\\s*\(n)"),
           let p = num(m[0]), let v = num(m[1]) {
            let r = fmt(p * v / 100)
            return say("\(fmt(p))% of \(fmt(v)) is \(r).", "\(fmt(v)) का \(fmt(p))% है \(r)।", "\(fmt(v)) ka \(fmt(p))% hai \(r).")
        }
        if let m = groups(t, "\(n)\\s*(?:ka|ki|का|की)\\s*\(n)\\s*(?:%|percent|pratishat|प्रतिशत)"), let v = num(m[0]), let p = num(m[1]) {
            let r = fmt(p * v / 100)
            return say("\(fmt(p))% of \(fmt(v)) is \(r).", "\(fmt(v)) का \(fmt(p))% है \(r)।", "\(fmt(v)) ka \(fmt(p))% hai \(r).")
        }
        // Unit conversions
        let conv: [(String, String, Double, Double, String, String)] = [
            ("km|kilometers?|kilometres?", "miles?", 0.621371, 0, "km", "miles"),
            ("miles?", "km|kilometers?|kilometres?", 1.609344, 0, "miles", "km"),
            ("kgs?|kilograms?|kilos?", "pounds?|lbs?", 2.20462, 0, "kg", "pounds"),
            ("pounds?|lbs?", "kgs?|kilograms?", 0.453592, 0, "pounds", "kg"),
            ("feet|foot|ft", "meters?|metres?|m", 0.3048, 0, "feet", "metres"),
            ("meters?|metres?", "feet|ft", 3.28084, 0, "metres", "feet"),
            ("inch(?:es)?", "cm|centimeters?|centimetres?", 2.54, 0, "inches", "cm"),
            ("cm|centimeters?|centimetres?", "inch(?:es)?", 0.393701, 0, "cm", "inches"),
        ]
        for (from, to, k, _, a, b) in conv {
            if let m = groups(t, "\(n)\\s*(?:\(from))\\b.{0,12}\\b(?:to|in|into|mein|में)\\s*(?:\(to))\\b"), let v = num(m[0]) {
                return say("\(fmt(v)) \(a) is about \(fmt(v * k)) \(b).", "\(fmt(v)) \(a) लगभग \(fmt(v * k)) \(b) होते हैं।",
                           "\(fmt(v)) \(a) lagbhag \(fmt(v * k)) \(b) hote hain.")
            }
        }
        if let m = groups(t, "\(n)\\s*(?:°|degrees?)?\\s*(?:c|celsius)\\b.{0,12}\\b(?:to|in)\\s*(?:f|fahrenheit)\\b"), let v = num(m[0]) {
            return say("\(fmt(v))°C is \(fmt(v * 9 / 5 + 32))°F.", "\(fmt(v))°C यानी \(fmt(v * 9 / 5 + 32))°F।", "\(fmt(v))°C matlab \(fmt(v * 9 / 5 + 32))°F.")
        }
        if let m = groups(t, "\(n)\\s*(?:°|degrees?)?\\s*(?:f|fahrenheit)\\b.{0,12}\\b(?:to|in)\\s*(?:c|celsius)\\b"), let v = num(m[0]) {
            return say("\(fmt(v))°F is \(fmt((v - 32) * 5 / 9))°C.", "\(fmt(v))°F यानी \(fmt((v - 32) * 5 / 9))°C।", "\(fmt(v))°F matlab \(fmt((v - 32) * 5 / 9))°C.")
        }
        // a op b (what is 12 times 7, 144 divided by 12, 25 plus 17)
        if let m = groups(t, "\(n)\\s*(\\+|plus|jama|-|minus|\\*|x|×|times|multiplied by|into|guna|/|÷|divided by|by)\\s*\(n)"),
           Text.matches(t, "\\b(what|how much|calculate|kitna|kitne|hota|hai|is|equals|=)\\b|कितना|\\?"),
           let a = num(m[0]), let b = num(m[2]) {
            let op = m[1]
            var r: Double?
            if ["+", "plus", "jama"].contains(op) { r = a + b }
            else if ["-", "minus"].contains(op) { r = a - b }
            else if ["*", "x", "×", "times", "multiplied by", "into", "guna"].contains(op) { r = a * b }
            else if b != 0 { r = a / b }
            if let r { return say("That's \(fmt(r)).", "जवाब है \(fmt(r))।", "Jawab hai \(fmt(r)).") }
        }
        return nil
    }

    // MARK: Days and clock times (a small model gets these wrong; code doesn't)

    static let dayWords: [(en: String, hi: String, pattern: String)] = [
        ("Monday", "सोमवार", "monday|somvaa?r|somwaa?r|सोमवार"), ("Tuesday", "मंगलवार", "tuesday|mangalvaa?r|mangalwaa?r|मंगलवार"),
        ("Wednesday", "बुधवार", "wednesday|budhvaa?r|budhwaa?r|बुधवार"), ("Thursday", "गुरुवार", "thursday|guruvaa?r|guruwaa?r|brihaspativaa?r|गुरुवार|बृहस्पतिवार"),
        ("Friday", "शुक्रवार", "friday|shukravaa?r|shukrawaa?r|शुक्रवार"), ("Saturday", "शनिवार", "saturday|shanivaa?r|shaniwaa?r|शनिवार"),
        ("Sunday", "रविवार", "sunday|ravivaa?r|raviwaa?r|itwaa?r|रविवार|इतवार"),
    ]

    /// "If today is Monday, what day is it 15 days later?" / "Agar aaj Monday hai to 15 din baad kaunsa din hoga?"
    static func dayAfter(_ t: String, lang: ReplyLang) -> String? {
        guard Text.matches(t, "\\b(what|which|kaun ?sa|kaun|kya|day|din hoga|vaar|var)\\b|कौन|क्या|वार") else { return nil }
        var n: Int?
        var sign = 1
        if let m = groups(t, "\\b(\\d{1,4})\\s*(?:days?|din|दिन)\\s*(?:from|after|later|baad|bad|ke baad|के बाद|बाद|ago|pehle|पहले)") {
            n = Int(m[0])
            if Text.matches(t, "\\b\\d{1,4}\\s*(?:days?|din|दिन)\\s*(?:ago|pehle|पहले)") { sign = -1 }
        } else if let m = groups(t, "\\b(?:after|in)\\s+(\\d{1,4})\\s*days?\\b") { n = Int(m[0]) }
        guard let n else { return nil }
        var base: Int?
        var baseIsToday = false
        for (i, d) in dayWords.enumerated() where Text.matches(t, "\\b(\(d.pattern))\\b|\(d.pattern)") { base = i; break }
        if base == nil, Text.matches(t, "\\b(now|today|aaj|abhi)\\b|आज|अभी") {
            let wd = Calendar(identifier: .gregorian).component(.weekday, from: Date())   // 1 = Sunday
            base = (wd + 5) % 7
            baseIsToday = true
        }
        guard let b = base else { return nil }
        let r = ((b + sign * n) % 7 + 7) % 7
        let from = dayWords[b], to = dayWords[r]
        let rel = sign > 0 ? "after" : "before"
        if baseIsToday {
            return L.pick(lang, "Today is \(from.en), so \(n) days \(sign > 0 ? "from now" : "ago") \(sign > 0 ? "is" : "was") a \(to.en).",
                          "आज \(from.hi) है, तो \(n) दिन \(sign > 0 ? "बाद" : "पहले") \(to.hi) \(sign > 0 ? "होगा" : "था")।",
                          "Aaj \(from.en) hai, toh \(n) din \(sign > 0 ? "baad" : "pehle") \(to.en) \(sign > 0 ? "hoga" : "tha").")
        }
        return L.pick(lang, "\(n) days \(rel) \(from.en) is a \(to.en).",
                      "\(from.hi) के \(n) दिन \(sign > 0 ? "बाद" : "पहले") \(to.hi) होगा।",
                      "\(from.en) ke \(n) din \(sign > 0 ? "baad" : "pehle") \(to.en) hoga.")
    }

    /// "Leaves at 6:00 am, travels 3 and a half hours, then waits 40 minutes. When does it reach?"
    static func clockAfter(_ t: String, lang: ReplyLang) -> String? {
        guard Text.matches(t, "\\b(when|what time|kab|kitne baje|kis time|reach|reaches|arrive|arrives|pahunch\\w*|finish|end|khatam)\\b|कब|कितने बजे|पहुँच|पहुंच") else { return nil }
        var h: Int, mi = 0
        if let m = groups(t, "\\b(\\d{1,2})[:.](\\d{2})\\b"), let a = Int(m[0]), let b = Int(m[1]), a < 24, b < 60 { h = a; mi = b }
        else if let m = groups(t, "\\b(\\d{1,2})\\s*(?:am|pm|a\\.m\\.|p\\.m\\.|baje|बजे|o'?clock)"), let a = Int(m[0]), a < 24 { h = a }
        else { return nil }
        let pm = Text.matches(t, "\\b\\d{1,2}(?:[:.]\\d{2})?\\s*(?:pm|p\\.m\\.)|\\b(shaam|sham|raat|evening|night)\\b|शाम|रात")
        let am = Text.matches(t, "\\b\\d{1,2}(?:[:.]\\d{2})?\\s*(?:am|a\\.m\\.)|\\b(subah|morning)\\b|सुबह")
        if pm && h < 12 { h += 12 }
        if am && h == 12 { h = 0 }
        var add = 0.0
        let hr = "(?:hours?|hrs?|ghante|ghanta|घंटे|घंटा)"
        for m in allGroups(t, "(?:(saadhe|sadhe|साढ़े|साढे)\\s*)?\\b(\\d+(?:\\.\\d+)?)\\s*(and a half|aur aadha|½)?\\s*\(hr)") {
            guard let v = Double(m[1]) else { continue }
            add += (v + (m[0].isEmpty && m[2].isEmpty ? 0 : 0.5)) * 60
        }
        if Text.matches(t, "\\b(dedh|derh)\\s*(ghante|ghanta)|डेढ़ घंट") { add += 90 }
        if Text.matches(t, "\\b(dhai|dhaai)\\s*(ghante|ghanta)|ढाई घंट") { add += 150 }
        if Text.matches(t, "\\b(half an hour|aadha ghanta|adha ghanta)\\b|आधा घंटा") { add += 30 }
        for m in allGroups(t, "\\b(\\d+)\\s*(?:minutes?|mins?|minat|मिनट)") { add += Double(m[0]) ?? 0 }
        guard add > 0 else { return nil }
        let total = (h * 60 + mi + Int(add.rounded())) % (24 * 60)
        let H = total / 60, M = total % 60
        let twelve = H % 12 == 0 ? 12 : H % 12
        let clock = String(format: "%d:%02d", twelve, M)
        let en = "\(clock) \(H < 12 ? "am" : "pm")"
        let hiDay = H < 4 ? "रात" : H < 12 ? "सुबह" : H < 16 ? "दोपहर" : H < 20 ? "शाम" : "रात"
        let hgDay = H < 4 ? "raat" : H < 12 ? "subah" : H < 16 ? "dopahar" : H < 20 ? "shaam" : "raat"
        return L.pick(lang, "That makes it \(en).", "तब \(hiDay) के \(clock) बजेंगे।", "Tab \(hgDay) ke \(clock) bajenge.")
    }

    static func allGroups(_ s: String, _ pattern: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (1..<m.numberOfRanges).map { i in m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
        }
    }

    static func groups(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return nil }
        return (1..<m.numberOfRanges).compactMap { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : (s as NSString).substring(with: r)
        }
    }
}
