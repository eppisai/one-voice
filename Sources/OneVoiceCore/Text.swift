import Foundation

/// The language the user spoke, so the reply can match it.
public enum ReplyLang: String, Codable, Sendable {
    case en, hi, hinglish
}

public enum Text {
    /// Case-insensitive regex search.
    /// Uses NSRegularExpression on UTF-16, so a Hindi word glued to the next letter (पिन्चारात) still matches.
    /// (Swift's String.range(of:) refuses matches that end inside a combined Devanagari character.)
    public static func matches(_ s: String, _ pattern: String) -> Bool {
        guard let re = cache(pattern) else { return false }
        return re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    private static var regexCache: [String: NSRegularExpression] = [:]
    private static let cacheLock = NSLock()
    static func cache(_ pattern: String) -> NSRegularExpression? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let r = regexCache[pattern] { return r }
        let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        regexCache[pattern] = r
        return r
    }

    /// All matches of a regex.
    public static func all(_ s: String, _ pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    public static func replace(_ s: String, _ pattern: String, with template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    /// Literal substring test that works for Devanagari (Swift's grapheme-based `contains` can miss
    /// a word inside a longer word with vowel signs).
    public static func has(_ s: String, _ needle: String) -> Bool {
        (s.lowercased() as NSString).range(of: needle.lowercased(), options: [.literal]).location != NSNotFound
    }

    public static func hasDevanagari(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
    }

    /// Lowercased word tokens (Latin and Devanagari), punctuation removed.
    public static func words(_ s: String) -> [String] {
        let cleaned = s.lowercased().unicodeScalars.map { c -> Character in
            // The danda "।" / "॥" (U+0964/U+0965) is punctuation, so "हाँ।" is the word "हाँ".
            if c.value == 0x0964 || c.value == 0x0965 { return " " }
            if CharacterSet.letters.contains(c) || CharacterSet.decimalDigits.contains(c)
                || CharacterSet.nonBaseCharacters.contains(c) || (0x0900...0x097F).contains(c.value) || c == "'" {
                return Character(c)
            }
            return " "
        }
        return String(cleaned).split(separator: " ").map { String($0).replacingOccurrences(of: "'s", with: "") }.filter { !$0.isEmpty }
    }

    static let hinglishMarkers: Set<String> = [
        "hai", "hain", "kya", "mera", "meri", "mere", "kaise", "kaisa", "kaisi", "nahi", "nahin", "ka", "ki", "ke", "ko",
        "mein", "aaj", "abhi", "batao", "bataiye", "karo", "yaad", "rakhna", "rakho", "tum", "aap", "mujhe", "maine",
        "haan", "kitna", "kitne", "kaun", "kahan", "kyun", "kyon", "accha", "acha", "theek", "thik", "wala", "wali",
        "bhi", "toh", "hoon", "hu", "tha", "thi", "mausam", "kal", "naam", "kab", "kuch", "sab", "liye", "par", "bahut",
    ]

    /// Devanagari → Hindi; enough Hindi words in Latin letters → Hinglish; otherwise English.
    public static func detectLang(_ s: String) -> ReplyLang {
        if hasDevanagari(s) { return .hi }
        let w = words(s)
        guard !w.isEmpty else { return .en }
        let hits = w.filter { hinglishMarkers.contains($0) }.count
        return (hits >= 2 || (hits >= 1 && w.count <= 4)) ? .hinglish : .en
    }

    /// Splits an utterance into clauses, so a secret clause can be handled apart from a question.
    public static func clauses(_ s: String) -> [String] {
        var parts = [String]()
        var current = ""
        for ch in s {
            current.append(ch)
            if ".?!।".contains(ch) {
                parts.append(current); current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(current) }
        // Also split on " also " / " and also " / " aur " joining a new request.
        var out = [String]()
        for p in parts {
            let pieces = p.components(separatedBy: " also, ").flatMap { $0.components(separatedBy: " Also ") }
                .flatMap { $0.components(separatedBy: ", also ") }.flatMap { $0.components(separatedBy: " and also ") }
            out.append(contentsOf: pieces)
        }
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public enum ConfirmationAction { case general, send, forget }

    /// A positive word inside a refusal or unrelated instruction isn't consent.
    /// Only accept a whole affirmative reply or a phrase for this exact action.
    public static func isYes(_ s: String, for action: ConfirmationAction = .general) -> Bool {
        guard !isNo(s) else { return false }
        let reply = words(s).joined(separator: " ")
        switch reply {
        case "yes", "yeah", "yep", "ok", "okay", "sure", "yes please", "yes go ahead",
             "go ahead", "please go ahead", "yes do it", "haan", "han", "ha", "haan ji", "ji haan",
             "theek", "thik", "theek hai", "thik hai", "haan karo", "हाँ", "हां", "जी हाँ",
             "जी हां", "हाँ जी", "हां जी", "ठीक", "ठीक है", "हाँ करो", "हां करो":
            return true
        case "send it", "yes send it", "yes please send it", "please send it", "yes search", "yes search online",
             "yes check online", "haan bhejo", "bhej do", "haan check karo", "हाँ भेजो", "भेज दो":
            return action == .send
        case "yes forget it", "yes forget that", "haan bhool jao", "हाँ भूल जाओ":
            return action == .forget
        default:
            return false
        }
    }

    public static func isNo(_ s: String) -> Bool {
        let w = Set(words(s))
        return !w.isDisjoint(with: ["no", "nope", "nahi", "nahin", "mat", "cancel", "नहीं", "नही", "मत"])
            || !w.isDisjoint(with: ["don't", "dont", "not"]) && !w.isDisjoint(with: ["send", "search", "sure", "forget", "share", "delete"])
    }

    /// Levenshtein distance, for "within one edit" matching.
    public static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
