import Foundation

/// The only thing that may go to the cloud: one short question built from the current utterance.
public struct CloudQuery: Codable, Sendable {
    public var v = 1
    public var requestID = UUID().uuidString.prefix(8).lowercased()
    public var query: String
    public var replyLang: ReplyLang
    public var maxWords = 40
    public var needsSearch: Bool
}

/// Builds the cloud question from the current (masked, secret-free) utterance only.
/// It has no access to memory, history or camera text.
public enum QueryBuilder {
    static let fillers = "^\\s*(hey|hi|hello|ok|okay|so|and|also|please|one voice)[,!. ]+|\\b(can you|could you|would you|please|kindly|tell me|let me know|mujhe batao|mujhe bataiye|mujhe bata|zara|batao|bataiye|bata do|kya aap|aap)\\b"

    public static func build(from text: String, lang: ReplyLang, needsSearch: Bool, policy: Policy, stripNames: [String] = []) -> CloudQuery {
        var q = Text.replace(text, fillers, with: " ")
        for n in stripNames where n.count >= 2 {
            q = Text.replace(q, "\\b\(NSRegularExpression.escapedPattern(for: n))('s|’s)?\\b", with: "")
        }
        q = Text.replace(q, "\\s+", with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.!"))
        if q.count > policy.maxQueryChars { q = String(q.prefix(policy.maxQueryChars)) }
        return CloudQuery(query: q, replyLang: lang, needsSearch: needsSearch)
    }
}

public enum GateDecision: Equatable, Sendable {
    case allow
    case confirm(rule: String, why: String)
    case block(rule: String, why: String)
}

/// Deterministic outbound check (rules G1–G8). Fails closed.
public enum OutboundGate {
    static let possessive = "\\b(my|mine|our|mera|meri|mere|hamara|humara|apna|apni)\\b|मेरा|मेरी|मेरे|हमारा"
    static let contact = "[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}|https?://|www\\.|\\+91|\\b[6-9][0-9]{9}\\b|\\b(flat|house|plot) (no|number)\\b"
    static let relation = "\\b(sister|brother|mother|father|mom|dad|wife|husband|son|daughter|friend|boss|uncle|aunt|behen|bhai|maa|papa|beti|beta|dost)\\b"

    public static func check(_ q: CloudQuery, vaultValues: [String], memoryValues: [String], secretWindowOpen: Bool,
                             turnUsedPrivateContext: Bool, policy: Policy) -> GateDecision {
        let normalized = NumberNormalizer.normalize(q.query, secretContext: secretWindowOpen)
        // G2: any vault value, however it was said: digits in any number form, text in any case
        // ("purple elephant dance", "Mango@Sunrise" from "Mango@Sunrise77", "tiger king nine nine" = "tiger king 99").
        let probe = NumberNormalizer.normalize(q.query, secretContext: true)
        let hays = [q.query, normalized, NumberNormalizer.normalize(q.query, secretContext: false), probe]
        for v in vaultValues where !v.isEmpty {
            if SecretForms.hasLetter(v) {
                if SecretForms.mentioned(v, in: hays) { return .block(rule: "G2", why: "contains a saved secret") }
            } else if normalized.contains(v) || (v.count >= 4 && probe.contains(v)) {
                return .block(rule: "G2", why: "contains a saved secret")
            }
        }
        // G9: right after a secret was named, a password-like token (letters mixed with digits or symbols) never leaves.
        if secretWindowOpen, q.query.range(of: "(?=[A-Za-z0-9#@$%&*!_]*[0-9#@$%&*!_])(?=[A-Za-z0-9#@$%&*!_]*[A-Za-z])[A-Za-z0-9#@$%&*!_]{5,}", options: .regularExpression) != nil {
            return .block(rule: "G9", why: "looks like part of a password")
        }
        // G7: the turn used memory, the camera or the vault.
        if turnUsedPrivateContext { return .block(rule: "G7", why: "this turn used private context") }
        // G5: contact details.
        if Text.matches(normalized, contact) { return .block(rule: "G5", why: "contains contact details") }
        // G6: too long.
        if q.query.count > policy.maxQueryChars { return .block(rule: "G6", why: "too long") }
        // G4: first-person possessive.
        if Text.matches(q.query, possessive) { return .block(rule: "G4", why: "contains a personal reference") }
        // G3: a saved personal value.
        let qWords = Text.words(q.query)
        for m in memoryValues {
            let hit = qWords.contains { w in w == m || (m.count >= 5 && w.count >= 5 && Text.editDistance(w, m) <= 1) }
            if hit {
                return policy.memoryMatchAction == "block" ? .block(rule: "G3", why: "contains something you told me")
                                                           : .confirm(rule: "G3", why: "contains something you told me")
            }
        }
        // G1: long digit runs (years 1900–2099 allowed).
        let longRuns = NumberNormalizer.digitRuns(normalized).filter { run in
            run.count > policy.maxDigitRun && !(run.count == 4 && (1900...2099).contains(Int(run) ?? 0))
        }
        if !longRuns.isEmpty {
            return secretWindowOpen ? .block(rule: "G1", why: "numbers right after a secret")
                                    : .confirm(rule: "G1", why: "contains a number")
        }
        // G8: a name next to a relation word.
        if Text.matches(q.query, relation) { return .confirm(rule: "G8", why: "mentions a person") }
        return .allow
    }
}
