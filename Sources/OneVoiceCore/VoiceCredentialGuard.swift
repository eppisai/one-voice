import Foundation

/// Read-only check before a voice transcript reaches Assistant.handle. A positive result
/// requests a local retry. Never repair a credential by splicing the two recognizers.
public enum VoiceCredentialGuard {
    public static func needsClarification(selected: String, en: String = "", hi: String = "",
                                          vault: VaultStore? = nil) -> Bool {
        retryReason(selected: selected, en: en, hi: hi, vault: vault) != nil
    }

    /// Fixed reason codes only. Never echo, infer or log protected words or digits.
    public enum Retry: String { case unclear, disagreement, replacement }
    public static func retryReason(selected: String, en: String = "", hi: String = "",
                                   vault: VaultStore? = nil) -> Retry? {
        let chosen = Reading(selected)
        let others = Set([en, Romanize.latin(hi)]).subtracting(["", selected, Romanize.latin(selected)]).map(Reading.init)
        // Only the chosen reading's own uncertainty asks for a retry, unless another, certain reading carries the same
        // value. A discarded recogniser that merely formats the number differently ("11:40", "ग्यारह चालीस" for 1140)
        // must not veto a clean, confident read.
        if chosen.uncertain {
            let corroborated = chosen.value.map { v in others.contains { !$0.uncertain && $0.value == v } } ?? false
            if !corroborated { return .unclear }
        }
        // A credential present only in a discarded hypothesis must not become an
        // ordinary memory or cloud question via the preferred transcript.
        guard let value = chosen.value, let label = chosen.label else {
            return others.contains { $0.value != nil || $0.uncertain } ? .disagreement : nil
        }
        // Require deliberate non-voice input to replace an existing value.
        if let saved = vault?.value(label: label), saved != value { return .replacement }
        for other in others {
            if let otherLabel = other.label {
                // Contradiction = a certainly-read value that differs, or the same value under a different secret word
                // (PIN vs OTP). The same word with a number it couldn't parse, or a value in an uncertain format
                // ("11:40"), is not evidence against the chosen read.
                if let otherValue = other.value, !other.uncertain, otherValue != value || otherLabel != label { return .disagreement }
            } else if value.allSatisfy(\.isNumber), !other.digits.isEmpty, !other.uncertain {
                // A secondary recognizer can return just a fragment, without even
                // the credential label. Any extra, reordered or different digit
                // contradicts the chosen read. Never use a fragment to fill gaps.
                var available = value[...]
                for digit in other.digits.joined() {
                    guard let index = available.firstIndex(of: digit) else { return .disagreement }
                    available = available[available.index(after: index)...]
                }
            }
        }
        return nil
    }

    private struct Reading {
        let label: String?
        let value: String?
        let digits: [String]
        let uncertain: Bool

        init(_ text: String) {
            // A disposable redactor cannot change the live secret window or vault.
            let red = SecretRedactor(policy: Policy()).process(text)
            let normalized = NumberNormalizer.normalize(text, secretContext: true)
            digits = NumberNormalizer.digitRuns(normalized).filter { $0.count >= 2 }
            label = red.secrets.first?.label ?? red.keywordLabel
            value = red.secrets.first.map { Assistant.vaultForm($0.value) }
            if label == nil, Assistant.bareNumber(text) != nil {
                uncertain = true
                return
            }
            let soundAlike = "(?:" + SecretRedactor.soundAlike + #"|\b(?:पेन|बिन|पिन्न|बेन)\b)"#
            let nearPIN = Text.matches(normalized, soundAlike + #"\s*(?:(?:is|hai|number|है|नंबर)\s*)?[:=-]?\s*[0-9]"#)
                && Text.matches(text, #"\b(?:my|mera|meri|bank|upi|atm)\b|मेरा|मेरी|बैंक|एटीएम"#)
            if !digits.isEmpty, nearPIN, SecretRedactor.keyword(in: text) == nil {
                uncertain = true
                return
            }
            guard label != nil else { uncertain = false; return }
            // Interrupted dictation and explicit corrections are evidence of
            // uncertainty. The number of digits alone cannot prove completeness.
            let unfinished = Text.matches(text, #"(?:\b(?:pin|otp|cvv|password|passcode)\s+(?:is|hai)|(?:पिन|ओटीपी|पासवर्ड)\s+है)\s*[.!…।]*$"#)
            let partial = Text.matches(text, #"\b(?:starts? with|ends? with|(?:first|last)(?: \w+)? digits?|maybe|sorry|or|actually)\b|शायद|या फिर|(?:…|\.\.\.)\s*$"#)
            let numeric = value?.allSatisfy(\.isNumber) == true
            let clock = Text.matches(text, #"[0-9०-९]\s*:\s*[0-9०-९]"#)
            uncertain = red.secrets.count > 1 || unfinished || (value != nil && partial)
                || (value?.contains(", ") == true)
                || (numeric && (digits.count > 1 || clock))
                || (value == nil && Text.matches(NumberNormalizer.normalize(text, secretContext: false), #"[0-9]"#)
                    && !Text.matches(text, SecretRedactor.questionish))
        }
    }
}
