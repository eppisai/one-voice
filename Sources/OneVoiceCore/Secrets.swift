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
    }

    private let policy: Policy
    private var windowLeft = 0
    private var windowLabel = "pin"
    private var partial: [String: String] = [:]

    public init(policy: Policy) { self.policy = policy }

    static let keywords: [(pattern: String, label: String)] = [
        ("\\b(upi|atm|bank|debit|credit)?\\s*m?pin\\b(?!\\s*code)", "PIN"),
        ("\\bpass\\s?(word|code)\\b|\\bpasswd\\b", "password"),
        ("\\botp\\b|one[- ]time (password|code)", "OTP"),
        ("\\bcvv\\b|\\bcvc\\b", "CVV"),
        ("\\b(account|a/c|card) (number|no)\\b", "account number"),
        ("\\baadh?aa?r\\b", "Aadhaar"),
        ("\\bpan (number|card)\\b", "PAN"),
        ("\\bkhufiya\\b|\\bsecret code\\b", "secret code"),
        ("पिन|पासवर्ड|ओटीपी|सीवीवी|आधार|खाता संख्या|गुप्त", "PIN"),
    ]

    static func keyword(in s: String) -> String? {
        for k in keywords where Text.matches(s, k.pattern) {
            if k.label == "PIN", Text.matches(s, "पासवर्ड") { return "password" }
            if k.label == "PIN", Text.matches(s, "ओटीपी") { return "OTP" }
            return k.label
        }
        return nil
    }

    /// Every secret value saved so far (also loaded from the vault), so a later mention in any form is caught.
    public var knownSecrets: Set<String> = []

    static let questionish = "\\?|\\b(what|who|which|when|where|how|why|is|are|search|google|check|look up|safe|kya|kaun|kab|kahan|kaise)\\b|क्या|कौन|कब|कहाँ|कैसे"
    static let soundAlike = "\\b(pen|bin|ben|been|pinn|pinne)\\b"

    public func process(_ input: String) -> Result {
        // "MyPin is 4821" (Whisper glues words) → "My Pin is 4821".
        let text = Text.replace(input, "\\b(my|mera|meri|the|bank|atm|upi)(pin|password|passcode|otp)\\b", with: "$1 $2")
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
        if context {
            let runs = NumberNormalizer.digitRuns(normalized).filter { $0.count >= 2 }
            if !runs.isEmpty {
                let key = label ?? windowLabel
                var value = ""
                if label != nil {
                    value = runs.joined()                      // a new statement replaces any partial
                } else if let prev = partial[key], prev.count < 4 {
                    value = prev + runs.joined()               // second half of a split secret
                }
                if !value.isEmpty { partial[key] = value; found.append((key, value)) }
                masked = normalized
                for run in runs { masked = masked.replacingOccurrences(of: run, with: String(repeating: "•", count: run.count)) }
            }
        }
        // A secret said again, in any form ("remember 4821", "four eight two one"), is masked and flagged.
        var mentionsKnown = false
        let probeRuns = NumberNormalizer.digitRuns(probe)
        for secret in knownSecrets where secret.count >= 3 && probeRuns.contains(where: { $0.contains(secret) }) {
            mentionsKnown = true
            masked = probe
            for run in probeRuns where run.contains(secret) {
                masked = masked.replacingOccurrences(of: run, with: String(repeating: "•", count: run.count))
            }
        }
        // Long digit runs (6+) look like OTPs or account numbers: mask them for display.
        for run in NumberNormalizer.digitRuns(masked) where run.count >= 6 {
            masked = masked.replacingOccurrences(of: run, with: String(repeating: "•", count: run.count))
        }
        let asks = label != nil && found.isEmpty && questionish
        return Result(masked: masked, normalized: normalized, secrets: found, keywordLabel: label,
                      windowOpen: windowApplies, asksForSecret: asks, mentionsKnownSecret: mentionsKnown && found.isEmpty)
    }
}
