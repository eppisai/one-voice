import Foundation

/// Exact answers for arithmetic and common unit conversions, so a small model never guesses numbers.
public enum Calculator {
    static func fmt(_ x: Double) -> String {
        if abs(x - x.rounded()) < 1e-9 { return String(Int(x.rounded())) }
        return String(format: "%.2f", x).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    static func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: "")) }

    public static func answer(_ raw: String, lang: ReplyLang) -> String? {
        let t = NumberNormalizer.normalize(raw, secretContext: false).lowercased()
        let n = "([0-9][0-9,]*(?:\\.[0-9]+)?)"
        func say(_ en: String, _ hi: String, _ hg: String) -> String { L.pick(lang, en, hi, hg) }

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

    static func groups(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return nil }
        return (1..<m.numberOfRanges).compactMap { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : (s as NSString).substring(with: r)
        }
    }
}
