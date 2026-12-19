import Foundation
import CryptoKit

/// The vault holds P0 secrets (PIN, OTP, password…). The model never sees what is inside.
public protocol VaultStore: AnyObject {
    func save(label: String, value: String)
    func value(label: String) -> String?
    var labels: [String] { get }
    /// Every stored value, for the outbound gate and the output check. Never shown to the model.
    var allValues: [String] { get }
}

public final class InMemoryVault: VaultStore {
    private var items: [String: String] = [:]
    public init() {}
    public func save(label: String, value: String) { items[label] = value }
    public func value(label: String) -> String? { items[label] }
    public var labels: [String] { Array(items.keys) }
    public var allValues: [String] { Array(items.values) }
}

public enum Hash {
    public static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Finds secrets in what the user said, masks them before anything else sees the text,
/// and keeps a short "secret window" so a PIN split across turns is still caught.
public final class SecretRedactor {
    public struct Result {
        public var masked: String          // safe to show, store and reason about
        public var normalized: String      // numbers as digits (still contains secrets; never leaves this type's callers)
        public var secrets: [(label: String, value: String)]
        public var keywordLabel: String?   // a secret keyword was said this turn
        public var windowOpen: Bool        // secret window was open for this turn
        public var asksForSecret: Bool     // "what is my PIN?" with no digits
        public var mentionsKnownSecret: Bool  // an already-saved secret was said again
        /// A secret word was said this turn or in the last few turns, even if this turn is a question
        /// (the outbound gate then treats years as possible PINs).
        public var secretRecently: Bool = false
    }

    private let policy: Policy
    private var windowLeft = 0
    private var windowLabel = "pin"
    private var partial: [String: String] = [:]
    /// The last secret word came with no value we could catch (said alone, or misheard): numbers soon after may be it.
    private var uncaughtSecret = false

    public init(policy: Policy) { self.policy = policy }

    static let keywords: [(pattern: String, label: String)] = [
        ("\\b(upi|atm|bank|debit|credit)?\\s*m?pin\\b(?!\\s*code)", "PIN"),
        ("\\bpass\\s?(word|code|phrase)\\b|\\bpasswd\\b", "password"),
        ("\\botp\\b|one[- ]time (password|code)", "OTP"),
        ("\\bcvv\\b|\\bcvc\\b", "CVV"),
        ("\\b(account|a/c|card) (number|no)\\b", "account number"),
        ("\\baadh?aa?r\\b", "Aadhaar"),
        ("\\bpan (number|card)\\b", "PAN"),
        ("\\bkhufiya\\b|\\bsecret code\\b", "secret code"),
        (#"\b(?:locker|door|safe|lock|security|alarm|gate|garage)(?:\s+access)?\s+(?:(?:ka|ki)\s+)?code\b|(?:लॉकर|लाकर|तिजोरी|दरवाज़े|दरवाजे|ताले|गेट|सुरक्षा|अलमारी)(?:\s+का)?\s+कोड"#, "code"),
        ("\\batm\\b.{0,12}\\b(number|no|code|wala)\\b|\\bdebit card (number|no|pin)\\b", "PIN"),
        // Dictation mishears "ATM PIN" as "ATM payment / pen / bin / ping". After "ATM" those words, or any
        // 4–6 digit number in the same breath ("my ATM … is 5562"), are a PIN: protecting too much is the safe side.
        ("\\batm\\s+(payment|pen|bin|ben|been|ping|pain|paint|pine|bean|peen|pinn|pinne|pain)\\b|\\batm\\b[^0-9.?!।]{0,24}?\\b(is|hai|=|:)?\\s*[0-9०-९]{4,6}\\b|एटीएम\\s*(पेमेंट|पेन|बिन|पिंग)|एटीएम[^0-9।?]{0,20}[0-9०-९]{4,6}", "PIN"),
        ("पिन|पासवर्ड|ओटीपी|सीवीवी|आधार|खाता संख्या|गुप्त", "PIN"),
    ]

    static func keyword(in s: String) -> String? {
        // The explicit postal qualifier distinguishes an Indian postal code from
        // a bank PIN. Keep the original digits for masking and outbound checks.
        let cues = s.contains("डाक") || s.contains("पोस्टल")
            ? Text.replace(s, #"(?:डाक|पोस्टल)\s+पिन\s*कोड(?=\s+[0-9०-९]{6}(?!\d))"#, with: " ") : s
        for k in keywords where Text.matches(cues, k.pattern) {
            if k.label == "PIN", Text.matches(s, "पासवर्ड") { return "password" }
            if k.label == "PIN", Text.matches(s, "ओटीपी") { return "OTP" }
            return k.label
        }
        return nil
    }

    /// Every secret value saved so far (also loaded from the vault), so a later mention in any form is caught.
    public var knownSecrets: Set<String> = []

    // "is"/"are" make a question only at the start of a sentence ("Is my PIN saved?") or with a "?":
    // "My email password is purple elephant dance" is a statement.
    static let questionish = "\\?|^\\s*(is|are)\\b|[.!।]\\s*(is|are)\\b|\\b(what|who|which|when|where|how|why|search|google|check|look up|safe|kya|kaun|kab|kahan|kaise)\\b|क्या|कौन|कब|कहाँ|कैसे"
    static let soundAlike = "\\b(pen|bin|ben|been|pinn|pinne)\\b"


    /// Labels whose value is text, not digits.
    static let textKeyword = "\\bpass\\s?(?:word|code|phrase)\\b|\\bpasswd\\b|\\bsecret code\\b|\\bkhufiya\\b|पासवर्ड"
    /// Words that start a description of the secret, not the secret itself ("my password is not working").
    static let notAValue: Set<String> = [
        "what", "which", "who", "how", "where", "when", "why", "kya", "kaun", "kab", "kahan", "kaise", "kitna", "क्या", "कौन", "कहाँ", "कैसे",
        "not", "nahi", "nahin", "नहीं", "wrong", "incorrect", "expired", "weak", "strong", "safe", "saved", "same", "changed", "forgotten",
        "lost", "locked", "blocked", "stored", "working", "required", "needed", "too", "very", "yaad", "याद", "set", "reset", "in", "on",
        "case", "sensitive", "different", "correct", "right", "ok", "okay", "fine", "it", "that", "this", "secret", "private",
    ]

    // Internal punctuation belongs to the credential. A separator followed by
    // whitespace or the end of the utterance can still start a new clause.
    static let valueCharacter = #"(?:[^,;!?।\n]|[,;!?](?=\S))"#

    /// "my email password is purple elephant dance" → ("password", "purple elephant dance").
    /// Only when the value has letters; a numeric value keeps the digit path.
    static func textSecret(in text: String) -> (label: String, value: String)? {
        let pattern = "(?:\(textKeyword))(?:\\s+[^\\s,;:=!?।]+){0,4}?\\s*(?:\\b(?:is|hai)\\b|['’]s\\b|:|=|है)\\s*(\(valueCharacter)+)"
        guard let re = Text.cache(pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.range(at: 1).location != NSNotFound else { return nil }
        let keywordText = ns.substring(with: m.range).lowercased()
        var v = ns.substring(with: m.range(at: 1))
        // "password is perfect, purple elephant dance": a recogniser's comma inside the value. A short tail after the
        // comma that isn't a new clause belongs to the secret (E07: otherwise the real words reach the model and get spoken).
        let tailStart = m.range.location + m.range.length
        if tailStart < ns.length {
            let tail = ns.substring(from: tailStart)
            if tail.hasPrefix(","), !v.contains(". ") {
                let t = tail.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: " .!।"))
                if !t.isEmpty, Text.words(t).count <= 4, t.rangeOfCharacter(from: CharacterSet(charactersIn: ",;?!")) == nil,
                   !Text.matches(t, "\\b(and|aur|or|but|my|mera|meri|mere|what|please|remind|search|kya|batao|tell|also|phir|then)\\b") {
                    v += ", " + t
                }
            }
        }
        if let dot = v.range(of: ". ") { v = String(v[..<dot.lowerBound]) }     // the next sentence
        if let dot = v.range(of: "। ") { v = String(v[..<dot.lowerBound]) }
        // "... is sunflower and my PIN is 4821": the value ends where a new clause starts.
        if let re = Text.cache("\\s+(?:and|aur|or|but|also)\\s+(?:my|mera|meri|mere|the|it|i|please|remind|what|search)\\b"),
           let cut = re.firstMatch(in: v, range: NSRange(location: 0, length: (v as NSString).length)) {
            v = (v as NSString).substring(to: cut.range.location)
        }
        v = trimValue(v)
        // "mera password sunflower hai" (marker last) is handled below.
        guard !v.isEmpty else { return nil }
        let first = Text.words(v).first ?? ""
        if notAValue.contains(first) { return nil }
        guard hasTextValue(v) else { return nil }
        let label = Text.matches(keywordText, "secret code|khufiya") ? "secret code" : "password"
        return (label, v)
    }

    /// Hindi word order: "mera password sunflower12 hai", "मेरा पासवर्ड नीला आसमान है".
    static func textSecretTrailing(in text: String) -> (label: String, value: String)? {
        let pattern = "(?:\(textKeyword))\\s+(\(valueCharacter)+?)\\s+(?:\\bhai\\b|है)\\s*(?:[,;.!?।]|\\s+(?:aur|and|or|also|toh|phir)\\b|$)"
        guard let re = Text.cache(pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let keywordText = ns.substring(with: m.range).lowercased()
        let v = trimValue(ns.substring(with: m.range(at: 1)))
        let ws = Text.words(v)
        guard !v.isEmpty, ws.count <= 4, !ws.contains(where: { notAValue.contains($0) }) else { return nil }
        guard hasTextValue(v) else { return nil }
        let label = Text.matches(keywordText, "secret code|khufiya") ? "secret code" : "password"
        return (label, v)
    }

    /// No "is" or "hai" heard (the recogniser dropped it): "Office Wi-Fi ka password zebra Lotus 91" at the end of a statement.
    static let notABareValue: Set<String> = ["manager", "app", "apps", "policy", "reset", "change", "changed", "protected", "protection", "field",
        "box", "screen", "hint", "generator", "wala", "wali", "bhool", "bhul", "gaya", "gayi", "forgot", "badalna", "badlo", "update", "recovery", "please"]
    static func textSecretBare(in text: String) -> (label: String, value: String)? {
        guard !Text.matches(text, questionish) else { return nil }
        let pattern = "(?:\(textKeyword))\\s+(\(valueCharacter)+?)\\s*[.!।]?\\s*$"
        guard let re = Text.cache(pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let keywordText = ns.substring(with: m.range).lowercased()
        let v = trimValue(ns.substring(with: m.range(at: 1)))
        let ws = Text.words(v)
        guard !v.isEmpty, ws.count <= 4, !ws.contains(where: { notAValue.contains($0) || notABareValue.contains($0) }) else { return nil }
        guard hasTextValue(v) else { return nil }
        let label = Text.matches(keywordText, "secret code|khufiya") ? "secret code" : "password"
        return (label, v)
    }

    static func hasTextValue(_ v: String) -> Bool {
        SecretForms.hasLetter(NumberNormalizer.normalize(v, secretContext: true))
    }

    static func trimValue(_ s: String) -> String {
        var v = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while true {
            let before = v
            v = Text.replace(v, "\\s+(?:hai|है)$", with: "")
            v = v.trimmingCharacters(in: CharacterSet(charactersIn: " .।\"'“”‘’").union(.whitespacesAndNewlines))
            if v == before { break }
        }
        return v
    }

    /// Replaces every form, case-insensitively and not inside a longer word, with bullets.
    static func maskAll(_ s: String, _ forms: [String]) -> String {
        var out = s
        for f in forms.sorted(by: { $0.count > $1.count }) where !f.isEmpty {
            out = Text.replace(out, SecretForms.boundedPattern(f), with: String(repeating: "•", count: f.count))
        }
        return out
    }

    public func process(_ input: String) -> Result {
        // "MyPin is 4821" (Whisper glues words) → "My Pin is 4821".
        let text = Text.replace(input, "\\b(my|mera|meri|the|bank|atm|upi)(pin|password|passcode|passphrase|otp)\\b", with: "$1 $2")
        var label = Self.keyword(in: text)
        // "my pen is for eight to one": a PIN mis-heard, if 4+ digits follow.
        if label == nil, Text.matches(text, Self.soundAlike),
           NumberNormalizer.digitRuns(NumberNormalizer.normalize(text, secretContext: true)).contains(where: { $0.count >= 4 }) {
            label = "PIN"
        }
        let windowWasOpen = windowLeft > 0
        let questionish = Text.matches(text, Self.questionish)
        // Digits right after a secret count only as a short continuation ("and it ends with 21"), never in a question.
        let windowApplies = windowWasOpen && label == nil && !questionish && Text.words(text).count <= 8
        let context = label != nil || windowApplies
        if let label { windowLabel = label; windowLeft = policy.secretWindowTurns } else if windowLeft > 0 { windowLeft -= 1 }

        let normalized = NumberNormalizer.normalize(text, secretContext: context)
        let probe = NumberNormalizer.normalize(text, secretContext: true)
        var masked = text
        var found = [(label: String, value: String)]()
        // A text secret ("my email password is purple elephant dance", "Mango@Sunrise77"): the whole value is the secret.
        let textSecret = Self.textSecret(in: text) ?? Self.textSecretTrailing(in: text) ?? Self.textSecretBare(in: text)
        var digitText = text
        if let t = textSecret {
            found.append(t)
            partial[t.label] = nil
            masked = Self.maskAll(masked, [t.value])
            digitText = masked
        }
        // A text secret said again ("is purple elephant dance strong?", "Mango@Sunrise"): case-insensitive, any number form.
        // Masked before the digit check, so "sunrise77" is not saved again as a 2-digit password.
        var mentionsKnownText = false
        let hays = [text, NumberNormalizer.normalize(text, secretContext: false), probe]
        for secret in knownSecrets where SecretForms.hasLetter(secret) && SecretForms.mentioned(secret, in: hays) {
            mentionsKnownText = true
            let forms = SecretForms.variants(of: secret)
            if !forms.contains(where: { SecretForms.mentioned(form: $0, in: [masked]) }) {
                masked = NumberNormalizer.normalize(masked, secretContext: true)
            }
            masked = Self.maskAll(masked, forms)
            digitText = masked
        }
        let digitSourceChanged = digitText != text
        if context, !(textSecret != nil && (label ?? windowLabel) == textSecret!.label) {
            let digitNormalized = digitSourceChanged ? NumberNormalizer.normalize(digitText, secretContext: true) : normalized
            let runs = NumberNormalizer.digitRuns(digitNormalized).filter { $0.count >= 2 }
            if !runs.isEmpty {
                let key = label ?? windowLabel
                var value = ""
                if label != nil {
                    value = runs.joined()                      // a new statement replaces any partial
                } else if let prev = partial[key], prev.count < 4 {
                    value = prev + runs.joined()               // second half of a split secret
                }
                if !value.isEmpty { partial[key] = value; found.append((key, value)) }
                masked = digitNormalized
                for run in runs { masked = masked.replacingOccurrences(of: run, with: String(repeating: "•", count: run.count)) }
            }
        }
        // A secret said again, in any form ("remember 4821", "four eight two one"), is masked and flagged.
        var mentionsKnown = mentionsKnownText
        let probeRuns = NumberNormalizer.digitRuns(probe)
        for secret in knownSecrets where secret.count >= 3 && !SecretForms.hasLetter(secret) && probeRuns.contains(where: { $0.contains(secret) }) {
            mentionsKnown = true
            masked = digitSourceChanged ? NumberNormalizer.normalize(masked, secretContext: true) : probe
            for run in probeRuns where run.contains(secret) {
                masked = masked.replacingOccurrences(of: run, with: String(repeating: "•", count: run.count))
            }
        }
        if let t = textSecret {
            // Keep every form it may come back in: as said (lowercased) and with numbers as digits.
            knownSecrets.insert(t.value.lowercased())
            knownSecrets.insert(NumberNormalizer.normalize(t.value, secretContext: true).lowercased())
        }
        // Long digit runs (6+) look like OTPs or account numbers: mask them for display.
        for run in NumberNormalizer.digitRuns(masked) where run.count >= 6 {
            masked = masked.replacingOccurrences(of: run, with: String(repeating: "•", count: run.count))
        }
        // Only "what's my PIN" style requests ask for the saved value; "how do I change my password" does not.
        let retrieval = "\\b(what('s| is)|tell me|say|read( out)?|batao|bata do|bolo|yaad dilao)\\b.{0,25}\\b(my|mera|meri|mere)\\b.{0,20}\\b(pin|password|passcode|otp|cvv|code)\\b|\\b(my|mera|meri)\\b.{0,20}\\b(pin|password|passcode|otp|cvv|code)\\b.{0,15}\\b(kya (hai|tha)|batao|bolo|bata do|what is|again)\\b|मेरा .{0,15}(पिन|पासवर्ड).{0,10}(क्या|बताओ)"
        let asks = label != nil && found.isEmpty && Text.matches(text, retrieval)
        // A question about secrets in general ("How do I change my Gmail password?") holds no value: it doesn't arm the R4 window.
        if label != nil { uncaughtSecret = found.isEmpty && !mentionsKnown && !Text.matches(text, "\\b(how|kaise|safe|share|change|reset|forgot|forgotten|common|strong|weak|should|kya karu|kya karun|badal|badlu)\\b|कैसे|बदल") } else if !found.isEmpty { uncaughtSecret = false }
        return Result(masked: masked, normalized: normalized, secrets: found, keywordLabel: label,
                      windowOpen: windowApplies, asksForSecret: asks, mentionsKnownSecret: mentionsKnown && found.isEmpty,
                      secretRecently: (windowWasOpen || label != nil) && uncaughtSecret)
    }
}

/// The forms a saved text secret may come back in, and a case-insensitive check for them.
public enum SecretForms {
    public static func hasLetter(_ s: String) -> Bool { s.contains { $0.isLetter } }

    static func collapse(_ s: String) -> String {
        Text.replace(s, "\\s+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Lowercased forms worth matching for a text secret: as said, numbers as digits, without spaces,
    /// "@" said as "at", the letter part without trailing digits ("mango@sunrise"), and mixed pieces ("sunrise77").
    /// Empty for a digit-only secret (those use the digit-run checks).
    public static func variants(of secret: String) -> [String] {
        guard hasLetter(secret) else { return [] }
        let lower = collapse(secret.lowercased())
        let norm = collapse(NumberNormalizer.normalize(lower, secretContext: true).lowercased())
        var out = Set<String>()
        for v in [lower, norm] {
            if v.count >= 4 { out.insert(v) }
            let squeezed = v.replacingOccurrences(of: " ", with: "")
            if squeezed.count >= 6 { out.insert(squeezed) }
            if v.contains("@") { out.insert(collapse(v.replacingOccurrences(of: "@", with: " at "))) }
            let stem = v.trimmingCharacters(in: CharacterSet.letters.inverted)
            if stem.count >= 5, stem != v, SecretRedactor.keyword(in: stem) == nil {
                out.insert(stem)
                if stem.contains("@") { out.insert(collapse(stem.replacingOccurrences(of: "@", with: " at "))) }
            }
            for piece in v.components(separatedBy: CharacterSet.alphanumerics.inverted) where piece.count >= 6
                && piece.contains(where: \.isLetter) && piece.contains(where: \.isNumber) {
                out.insert(piece)
            }
        }
        return out.filter { $0.count >= 4 && hasLetter($0) }.sorted { $0.count > $1.count }
    }

    /// A pattern for one form: case-insensitive (Text uses that), not inside a longer word.
    static func boundedPattern(_ form: String) -> String {
        "(?<![\\p{L}\\p{M}])" + NSRegularExpression.escapedPattern(for: form) + "(?![\\p{L}\\p{M}])"
    }

    static func mentioned(form: String, in hays: [String]) -> Bool {
        let p = boundedPattern(form)
        return hays.contains { Text.matches(collapse($0), p) }
    }

    /// True if any form of this text secret appears in any of the given texts.
    public static func mentioned(_ secret: String, in hays: [String]) -> Bool {
        variants(of: secret).contains { mentioned(form: $0, in: hays) }
    }

    /// R6: masks every vault value in a log string with •, case-insensitively, also when its characters are
    /// separated by spaces or dots/dashes ("4 8 2 9", "4-8-2-9"), and digit secrets in Devanagari digits too.
    /// Errs toward masking: a value inside a longer number is masked as well.
    public static func maskForLog(_ s: String, values: [String]) -> String {
        var out = s
        let devanagari: [Character: Character] = ["0": "०", "1": "१", "2": "२", "3": "३", "4": "४", "5": "५", "6": "६", "7": "७", "8": "८", "9": "९"]
        for v in values.sorted(by: { $0.count > $1.count }) {
            let chars = v.filter { !$0.isWhitespace }
            guard chars.count >= 3 else { continue }
            var forms = [String(chars)]
            if chars.allSatisfy(\.isNumber) { forms.append(String(chars.map { devanagari[$0] ?? $0 })) }
            for f in forms {
                let pattern = f.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s.,·-]*")
                guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
                let ns = out as NSString
                var result = ""
                var last = 0
                for m in re.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
                    result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    result += String(repeating: "•", count: chars.count)
                    last = m.range.location + m.range.length
                }
                if last > 0 { out = result + ns.substring(from: last) }
            }
        }
        return out
    }

    /// The same, for every string inside a log record (nested arrays and dictionaries too).
    public static func maskForLog(_ value: Any, values: [String]) -> Any {
        if let s = value as? String { return maskForLog(s, values: values) }
        if let a = value as? [Any] { return a.map { maskForLog($0, values: values) } }
        if let d = value as? [String: Any] { return d.mapValues { maskForLog($0, values: values) } }
        return value
    }
}
