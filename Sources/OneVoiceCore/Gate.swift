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

    static let weatherWords = "\\b(weather|temperature|forecast|rain|raining|humid|humidity|aqi|air quality|pollution|mausam|barish|baarish|garmi|sardi|thand|nearby|near me|open now|around me|paas mein|aas paas)\\b|मौसम|बारिश|तापमान|वेदर|पास में"
    /// A place is already named: "in Pune", "Mumbai mein", "for Delhi", or a capitalised word after at/in/for.
    static let placeCue = "\\b(in|at|for|near|of)\\s+[A-Za-z][A-Za-z]+|\\b[A-Za-z]+\\s+(mein|me|ka|ki|ke)\\s+(weather|mausam|temperature|baarish|barish)|\\b(bengaluru|bangalore|mumbai|delhi|pune|chennai|hyderabad|kolkata|goa|jaipur|ahmedabad|noida|gurgaon|gurugram|lonavla|london|dubai)\\b"
    public static func build(from text: String, lang: ReplyLang, needsSearch: Bool, policy: Policy, stripNames: [String] = []) -> CloudQuery {
        var q = Text.replace(text, fillers, with: " ")
        for n in stripNames where n.count >= 2 {
            q = Text.replace(q, "\\b\(NSRegularExpression.escapedPattern(for: n))('s|’s)?\\b", with: "")
        }
        q = Text.replace(q, "\\s+", with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.!"))
        // "What is the weather today?" with no place searched the whole world (Ankara, Cape Town). Use the home city setting.
        let namesSomeone = stripNames.contains { n in n.count >= 2 && Text.matches(text, "\\b" + NSRegularExpression.escapedPattern(for: n) + "\\b") }
        // Never for a saved person's place or the user's own ("Kavya ke office ke paas", "near my office"): the gate decides those.
        if needsSearch, !policy.homeCity.isEmpty, !namesSomeone, !Router.isPersonal(text),
           !Text.matches(text, "\\b(office|ghar|home|house|school|college|mera|meri|mere|uske|uski|unke|unki|her|his)\\b|\\bmy\\b(?! (?:city|area))|मेरे|मेरी|मेरा|घर|ऑफिस"),
           Text.matches(q, weatherWords), !Text.matches(q, placeCue) {
            q = Text.replace(Text.replace(q, "[?]+$", with: ""), "\\s*\\b(near me|around me)\\b", with: "") + " in " + policy.homeCity
        }
        // Do not cut a question or a private value in half. Shorten common units
        // and instructions only. G6 rejects anything still over the limit.
        if q.count > policy.maxQueryChars {
            q = Text.replace(q, #"\b(?:km|kilomet(?:er|re)s?) per hour\b"#, with: "km/h")
            q = Text.replace(q, #"\bthe distance is (\d+(?:\.\d+)?) km\b"#, with: "$1 km apart")
            q = Text.replace(q, #"\bexplain step by step$"#, with: "Show steps")
        }
        return CloudQuery(query: q, replyLang: lang, needsSearch: needsSearch)
    }
}

public enum GateDecision: Equatable, Sendable {
    case allow
    /// `match` is the exact part of the line that triggered the question (a saved value, a relation word, a number),
    /// so the confirm sentence can name it.
    case confirm(rule: String, why: String, match: String = "")
    case block(rule: String, why: String)
}

/// Deterministic outbound check (rules G1–G8). Fails closed.
public enum OutboundGate {
    /// Government identifiers are outside the app's supported vault and tool scopes.
    /// Public questions about renewal, fees and offices remain available.
    static func containsIdentityRequest(_ text: String) -> Bool {
        let kind = #"\b(?:passport|aadhaar|aadhar|pan\s+card)\b|पासपोर्ट|आधार"#
        guard Text.matches(text, kind) else { return false }
        let detail = #"\b(?:numbers?|no|id|details?|digits?|share|insert|enter|attach|include|upload|bhej\w*|daal\w*)\b|नंबर|नम्बर|संख्या|भेज|डाल|\p{Nd}|[A-Z]\s*[0-9]{7}"#
        return Text.matches(text, detail)
    }

    static let possessive = "\\b(my|mine|our|mera|meri|mere|hamara|humara|apna|apni)\\b|मेरा|मेरी|मेरे|हमारा"
    static let contact = "[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}|https?://|www\\.|\\+91|\\b[6-9][0-9]{9}\\b|\\b(flat|house|plot) (no|number)\\b"
    static let relation = "\\b(sister|brother|mother|father|mom|dad|wife|husband|son|daughter|friend|boss|uncle|aunt|behen|bhai|maa|papa|beti|beta|dost)\\b"
    /// A secret word in the forms people say it, plus "pen" / "been" / "bin" (how speech recognition often hears "PIN")
    /// when it follows "my / mera" or sits next to a number.
    static let secretWord = "\\bm?pin\\b(?!\\s*code)|\\b(otp|pass\\s?(word|code|phrase)|passwd|cvv|cvc|code|khufiya)\\b|पिन|ओटीपी|पासवर्ड|सीवीवी|कोड"
        + "|\\b(my|mera|meri|mere|apna|apni|hamara)\\s+([a-z]+\\s+)?(pen|pinn|pinne|been|bin|ben)\\b|\\b(pen|pinn|pinne)\\b\\s*(number|no|is|hai|:)?\\s*[0-9]"
    /// Codes that are public, not secrets ("pin code" is a postal code).
    static let publicCode = "\\b(pin|zip|postal|area|dress|promo|coupon|discount|ifsc|swift|country|std|isd|source|qr|bar|morse|python|java|html|error|status|hs|sac)\\s+code\\b"

    /// True if the text names a secret (PIN, OTP, password, CVV, a code), in English, Hinglish or Hindi.
    public static func namesSecret(_ s: String) -> Bool {
        Text.matches(Text.replace(s, publicCode, with: " "), secretWord)
    }

    /// The secret context the gate should use for this turn: the secret window, a secret word in this turn
    /// (even one the vault didn't catch, like a misheard "PEN"), or a secret named in the last few turns.
    public static func secretContext(_ red: SecretRedactor.Result, _ raw: String) -> Bool {
        red.windowOpen || red.keywordLabel != nil || red.secretRecently || namesSecret(raw)
    }

    /// R8: a cloud answer may never ask the user for a PIN, OTP, password or CVV (a web page talking through our voice).
    /// Drops each such sentence; advice like "never share your OTP" stays. If nothing is left, says it couldn't check.
    public static func cleanCloudReply(_ s: String, lang: ReplyLang) -> String {
        let noun = "\\b(m?pin|otp|one[- ]time (password|code)|password|passcode|cvv|cvc)\\b"
        let asks = [
            "\\b(enter|share|tell|give|provide|confirm|send|type|say|read out|verify|submit|reply with|whatsapp|sms)\\b[^.!?।]{0,40}" + noun,
            "\\bwhat('s| is)\\s+(your|the user's|their)\\b[^.!?।]{0,20}" + noun,
            noun + "[^.!?।]{0,30}\\b(batao|bataiye|bata do|bata dijiye|bolo|boliye|bhejo|bhejiye|bhej do|share karo|share kijiye|share kar do|daalo|daliye|daaliye|enter karo|enter kijiye|enter karein|confirm karo|confirm kijiye|dijiye|de do|likho|likhiye)\\b",
            "(पिन|ओटीपी|पासवर्ड|सीवीवी).{0,30}(बताएं|बताएँ|बताइए|बताओ|बोलिए|बोलो|भेजें|भेजिए|भेजो|डालें|डालिए|दर्ज करें|दर्ज कीजिए|शेयर करें|शेयर कीजिए|दीजिए|दें)",
        ].joined(separator: "|")
        let negated = "\\b(never|(do|does|did|should|must|will) not|(don|doesn|shouldn|mustn|won)'?t|no one|nobody|avoid|mat|kabhi|nahi|nahin)\\b|मत|कभी|नहीं|न करें|न दें"
        guard let re = try? NSRegularExpression(pattern: "[^.!?।]+[.!?।]*|[.!?।]+") else { return s }
        let ns = s as NSString
        var kept = ""
        var dropped = false
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let sentence = ns.substring(with: m.range)
            if Text.matches(sentence, asks) && !Text.matches(sentence, negated) { dropped = true; continue }
            kept += sentence
        }
        guard dropped else { return s }
        let out = kept.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? L.couldntCheck(lang) : out
    }

    /// The saved-value words of the line, widened to the proper name they sit in ("Whitefield" → "DPS Whitefield").
    static func savedSpan(_ query: String, memoryValues: [String]) -> String {
        let tokens = Text.all(query, "[\\p{L}\\p{M}\\p{N}'’]+")
        func isHit(_ t: String) -> Bool {
            let w = t.lowercased()
            return memoryValues.contains { m in w == m || (m.count >= 5 && w.count >= 5 && Text.editDistance(w, m) <= 1) }
        }
        let function: Set<String> = ["is", "are", "was", "the", "a", "an", "what", "when", "where", "who", "how", "which", "why",
                                     "will", "does", "do", "did", "can", "in", "at", "of", "for", "to", "on", "kya", "kab", "kahan", "i"]
        func isName(_ t: String) -> Bool { (t.first?.isUppercase ?? false) && t.count >= 2 && !function.contains(t.lowercased()) }
        guard let first = tokens.firstIndex(where: isHit) else { return "" }
        var lo = first, hi = first
        while hi + 1 < tokens.count, isHit(tokens[hi + 1]) || isName(tokens[hi + 1]) { hi += 1 }
        while lo > 0, isHit(tokens[lo - 1]) || isName(tokens[lo - 1]) { lo -= 1 }
        return tokens[lo...hi].joined(separator: " ")
    }

    public static func check(_ q: CloudQuery, vaultValues: [String], memoryValues: [String], secretWindowOpen: Bool,
                             turnUsedPrivateContext: Bool, policy: Policy) -> GateDecision {
        if containsIdentityRequest(q.query) { return .block(rule: "G10", why: "identity document outside tool scope") }
        // R4: the line itself naming a secret ("PIN", "OTP", a misheard "PEN") counts as being right after one.
        let secretWindowOpen = secretWindowOpen || namesSecret(q.query)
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
                                                           : .confirm(rule: "G3", why: "contains something you told me",
                                                                      match: savedSpan(q.query, memoryValues: memoryValues))
            }
        }
        // G1: long digit runs. Years 1900–2099 pass, except right after a secret (R4: many PINs are birth years,
        // and a misheard "PIN" means the vault may not have caught it).
        let longRuns = NumberNormalizer.digitRuns(normalized).filter { run in
            run.count > policy.maxDigitRun && (secretWindowOpen || !(run.count == 4 && (1900...2099).contains(Int(run) ?? 0)))
        }
        if let n = longRuns.first {
            return secretWindowOpen ? .block(rule: "G1", why: "numbers right after a secret")
                                    : .confirm(rule: "G1", why: "contains a number", match: n)
        }
        // G8: a name next to a relation word.
        if let rel = Text.all(q.query, relation).first { return .confirm(rule: "G8", why: "mentions a person", match: rel) }
        return .allow
    }
}
