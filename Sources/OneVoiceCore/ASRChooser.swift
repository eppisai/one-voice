import Foundation

/// In Auto mode both on-device recognisers hear the same audio: Apple en-IN (English and Hinglish in
/// Latin letters) and Apple hi-IN dictation (Hindi in Devanagari). This picks the transcript to use.
public enum ASRChooser {
    public struct Pick: Sendable {
        public var text: String
        public var hindi: Bool
        public var reason: String
        /// Ask locally for another utterance before using this text for any action.
        public var needsRetry = false
    }

    // Hindi dictation can spell an English request entirely in Devanagari.
    // A lone "में" can also be an English "me". Look for grammar on both sides.
    private static let hindiCues: Set<String> = [
        "क्या", "कौन", "कौनसा", "कौनसी", "कहाँ", "कहां", "कैसे", "कैसा", "कैसी", "कब", "क्यों",
        "कितना", "कितने", "कितनी", "मेरा", "मेरी", "मेरे", "मुझे", "है", "हैं", "हूँ", "हूं", "था", "थी",
        "चाहिए", "बताओ", "बताइए", "करो", "करना", "कीजिए", "दिखाओ", "देखो", "पढ़ो", "खोजो", "मत", "नहीं"
    ]
    private static let englishSounds: Set<String> = [
        "आईएम", "आई", "एम", "एंड", "ऐंड", "यू", "योर", "व्हाट", "व्हाट्स", "वॉट", "वॉट्स", "लेट",
        "कैन", "कुड", "विल", "प्लीज", "प्लीज़", "टेल", "शो", "गिव", "मी", "द", "ऑफ", "ऑफ़", "फॉर", "फ़ॉर",
        "हैव", "हैस", "हस", "ही", "शी", "नेम", "गोइंग", "थैंक", "मदर", "फादर", "इज़"
    ]
    private static func englishRequest(_ text: String) -> Bool {
        let words = Text.words(text.replacingOccurrences(of: "’", with: "'"))
        guard words.count >= 3 else { return false }
        return Text.matches(words.joined(separator: " "),
            #"^(?:please )?(?:(?:can|could|would|will) you|(?:what|where|when|why|which|who|how) (?:is|are|was|can|do|does|did|should|much|many|long|far|the)|(?:show|tell|give|find|remind) me|compare|recommend|suggest|describe|explain|search for|look up) "#)
    }

    static func devanagariShare(_ s: String) -> Double {
        let letters = s.unicodeScalars.filter { CharacterSet.letters.contains($0) || (0x0900...0x097F).contains($0.value) }
        guard !letters.isEmpty else { return 0 }
        return Double(letters.filter { (0x0900...0x097F).contains($0.value) }.count) / Double(letters.count)
    }

    /// Real Hinglish says numbers in English ("Mera PIN seven three one six hai"). en-IN writes them as digits;
    /// Hindi dictation writes them as Devanagari words it may mishear. When the Hindi transcript is picked and its
    /// numbers don't match en-IN's digits, the run of number words is replaced with en-IN's digits.
    static let soundAlikes: Set<String> = ["फॉर", "फ़ॉर", "टु", "ऑफ़", "ऑफ", "थ्रू", "फ्री", "ट्री"]
    static func numberish(_ t: String) -> Bool {
        let k = t.trimmingCharacters(in: CharacterSet(charactersIn: ".,?!।"))
        if k.isEmpty { return false }
        if soundAlikes.contains(k) { return true }
        let n = NumberNormalizer.normalize(k, secretContext: true).replacingOccurrences(of: " ", with: "")
        return !n.isEmpty && n.allSatisfy(\.isNumber)
    }
    public static func withEnglishDigits(hindi h: String, english e: String) -> String? {
        guard let enRun = NumberNormalizer.digitRuns(NumberNormalizer.normalize(e, secretContext: true)).max(by: { $0.count < $1.count }),
              enRun.count >= 3 else { return nil }
        if NumberNormalizer.normalize(h, secretContext: true).replacingOccurrences(of: " ", with: "").contains(enRun) { return nil }
        let toks = h.split(separator: " ").map(String.init)
        var best: Range<Int>?
        var i = 0
        while i < toks.count {
            guard numberish(toks[i]) else { i += 1; continue }
            var j = i
            while j < toks.count, numberish(toks[j]) { j += 1 }
            if j - i >= 2, best == nil || (j - i) > best!.count { best = i..<j }
            i = j
        }
        guard let span = best else { return nil }
        let trail = String(toks[span.upperBound - 1].reversed().prefix { ".,?!।".contains($0) }.reversed())
        return (toks[..<span.lowerBound] + [enRun + trail] + toks[span.upperBound...]).joined(separator: " ")
    }

    /// enConfidence: mean segment confidence of the en-IN final result (0...1), or nil if unknown.
    /// The returned text is always in Latin letters (Hinglish), never Devanagari: when the Hindi dictation is the
    /// better hearing it is romanised here, the one place every voice transcript passes. `hindi` stays true so the
    /// reply can still be in Hindi or Hinglish.
    public static func pick(en: String, enConfidence: Double?, hi: String) -> Pick {
        var p = pickTranscript(en: en, enConfidence: enConfidence, hi: hi)
        if !p.needsRetry, p.hindi, let merged = withEnglishDigits(hindi: p.text, english: en) {
            p = Pick(text: merged, hindi: true, reason: p.reason + "; numbers taken from en-IN")
        }
        if Text.hasDevanagari(p.text) {
            p.text = Romanize.latin(p.text)
            p.reason += "; romanised"
        }
        return p
    }

    /// At least 3 en-IN words, and 3 in 4 of them also appear in the romanised dictation.
    static func recognisersAgree(english e: String, hindi h: String) -> Bool {
        let ew = Text.words(e)
        guard ew.count >= 3 else { return false }
        let rw = Set(Text.words(Romanize.latin(h)))
        return Double(ew.filter(rw.contains).count) >= 0.75 * Double(ew.count)
    }

    static func pickTranscript(en: String, enConfidence: Double?, hi: String) -> Pick {
        let e = en.trimmingCharacters(in: .whitespacesAndNewlines), h = hi.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.isEmpty { return Pick(text: e, hindi: false, reason: "no Hindi transcript") }
        let dev = devanagariShare(h)
        let hindiTokens = Text.words(h)
        let enWords = Text.words(e).count, hiWords = hindiTokens.count
        let conf = enConfidence ?? 0.6          // unknown confidence is treated as neutral
        // Privacy first: if only the Hindi transcript heard a secret word, use it (the English one may have garbled the PIN).
        if Text.matches(h, "पिन|पासवर्ड|ओटीपी|सीवीवी|खुफिया") && !Text.matches(e, "\\b(pin|password|otp|cvv|passcode)\\b") {
            return Pick(text: h, hindi: true, reason: "Hindi transcript holds a secret word")
        }
        // And the other way: a secret word only en-IN heard must reach the secret check.
        if Text.matches(e, "\\b(pin|password|otp|cvv|passcode)\\b") && !Text.matches(h, "पिन|पासवर्ड|ओटीपी|सीवीवी|पासकोड|\\b(pin|password|otp|cvv)\\b") {
            return Pick(text: e, hindi: false, reason: "en-IN transcript holds a secret word")
        }
        if dev >= 0.6, hindiCues.isDisjoint(with: hindiTokens),
           SecretRedactor.keyword(in: h) == nil, SecretRedactor.keyword(in: e) == nil {
            if OnlineFollowUp.transliteratedSearch(h) {
                if OnlineFollowUp.isRequest(e), !Text.hasDevanagari(e) {
                    return Pick(text: e, hindi: false, reason: "English online follow-up")
                }
                // Preserve the recognized words, including any dissent. The
                // assistant can only offer a preview, never silently search.
                if !Text.isNo(e), !e.contains(where: \.isNumber) {
                    return Pick(text: h, hindi: false, reason: "English search spelled in Devanagari")
                }
                return Pick(text: e, hindi: false, reason: "conflicting search request", needsRetry: true)
            }
            if englishRequest(e) || OnlineFollowUp.isRequest(e) && !Text.hasDevanagari(e) ||
               (englishSounds.intersection(hindiTokens).count >= 3 &&
                Text.matches(e, #"\b(?:my|your|his|her|mother|father|we|they|you)\b.+\b(?:is|has|have|are|was|will|going|name)\b"#)) ||
               Text.matches(e, #"^(?:okay |so )?i(?:['’]m| am| was| want to| need to) (?:thinking|looking|buy|choose|considering|planning|trying|deciding)\b"#) {
                return Pick(text: e, hindi: false, reason: "English request without Hindi grammar")
            }
            // Both recognisers heard the same English words; the dictation only spelled them in Devanagari
            // ("यू कुड हैव सर्च्ड ऑनलाइन" = "You could have searched online"). Not unclear: keep en-IN.
            if recognisersAgree(english: e, hindi: h) {
                return Pick(text: e, hindi: false, reason: "en-IN and romanised dictation agree")
            }
            // Conflicting, weak alternatives: reject the turn instead of acting
            // on a handful of English sounds written in another script.
            if (e.isEmpty || conf < 0.65 || Double(enWords) < 0.7 * Double(hiWords)),
               hiWords >= 4, englishSounds.intersection(hindiTokens).count >= 2 {
                return Pick(text: e, hindi: false, reason: "unclear bilingual transcription", needsRetry: true)
            }
        }
        // Latin first. en-IN writes English, Hinglish and English names in Latin letters, so it is the transcript
        // unless it failed. The Hindi dictation is used (romanised in `pick`) only when en-IN is empty, a fragment,
        // or English sound-alikes over speech the dictation heard as Hindi sentences.
        if e.isEmpty || !e.contains(where: \.isLetter) && !e.contains(where: \.isNumber) {
            return Pick(text: h, hindi: true, reason: "no English transcript")
        }
        let hindiGrammar = dev >= 0.6 && !hindiCues.isDisjoint(with: hindiTokens)
        let unsure = conf < 0.65
        // en-IN kept a fragment of a Hindi sentence ("Priya" for an 11-word sentence).
        if hindiGrammar, unsure, Double(enWords) < 0.5 * Double(hiWords) {
            return Pick(text: h, hindi: true, reason: String(format: "en-IN a fragment (%d vs %d words, conf %.2f)", enWords, hiWords, conf))
        }
        // en-IN wrote Hindi words in Latin letters: it understood the speech as Hinglish.
        if Romanize.hinglishCount(e) > 0 {
            // Both recognisers heard Hindi: say so when the reply-language check would read this Latin text as English.
            let hindiSpeech = hindiGrammar && Text.detectLang(e) == .en
            return Pick(text: e, hindi: hindiSpeech, reason: String(format: "en-IN Hinglish (conf %.2f)", conf))
        }
        // en-IN wrote unsure English words ("Charge art two, no hair") where the dictation heard a Hindi sentence.
        if hindiGrammar, unsure, Double(hiWords) >= 0.5 * Double(enWords) {
            return Pick(text: h, hindi: true, reason: String(format: "en-IN English sound-alikes over Hindi (conf %.2f)", conf))
        }
        return Pick(text: e, hindi: false, reason: String(format: "en-IN kept (conf %.2f, Devanagari %.0f%%)", conf, dev * 100))
    }
}
