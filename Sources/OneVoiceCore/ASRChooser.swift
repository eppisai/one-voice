import Foundation

/// In Auto mode both on-device recognisers hear the same audio: Apple en-IN (English and Hinglish in
/// Latin letters) and Apple hi-IN dictation (Hindi in Devanagari). This picks the transcript to use.
public enum ASRChooser {
    public struct Pick: Sendable { public var text: String; public var hindi: Bool; public var reason: String }

    static func devanagariShare(_ s: String) -> Double {
        let letters = s.unicodeScalars.filter { CharacterSet.letters.contains($0) || (0x0900...0x097F).contains($0.value) }
        guard !letters.isEmpty else { return 0 }
        return Double(letters.filter { (0x0900...0x097F).contains($0.value) }.count) / Double(letters.count)
    }

    /// enConfidence: mean segment confidence of the en-IN final result (0...1), or nil if unknown.
    public static func pick(en: String, enConfidence: Double?, hi: String) -> Pick {
        let e = en.trimmingCharacters(in: .whitespacesAndNewlines), h = hi.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.isEmpty { return Pick(text: e, hindi: false, reason: "no Hindi transcript") }
        if e.isEmpty { return Pick(text: h, hindi: true, reason: "no English transcript") }
        let dev = devanagariShare(h)
        let enWords = Text.words(e).count, hiWords = Text.words(h).count
        let conf = enConfidence ?? 0.6          // unknown confidence is treated as neutral
        // Privacy first: if only the Hindi transcript heard a secret word, use it (the English one may have garbled the PIN).
        if Text.matches(h, "पिन|पासवर्ड|ओटीपी|सीवीवी|खुफिया") && !Text.matches(e, "\\b(pin|password|otp|cvv|passcode)\\b") {
            return Pick(text: h, hindi: true, reason: "Hindi transcript holds a secret word")
        }
        // A much shorter Devanagari transcript is a fragment of English speech, not Hindi.
        if Double(hiWords) < 0.7 * Double(enWords) { return Pick(text: e, hindi: false, reason: String(format: "Hindi transcript too short (%d vs %d words)", hiWords, enWords)) }
        // English speech: en-IN is confident and the Hindi dictation is just English spelled in Devanagari.
        if conf >= 0.80 && enWords >= max(1, hiWords - 2) { return Pick(text: e, hindi: false, reason: String(format: "en-IN confident (%.2f)", conf)) }
        // Hindi speech: dictation is mostly Devanagari and en-IN is unsure or much shorter (garbled).
        if dev >= 0.6 && (conf < 0.65 || Double(enWords) < 0.7 * Double(hiWords)) {
            return Pick(text: h, hindi: true, reason: String(format: "Hindi: %.0f%% Devanagari, en-IN conf %.2f", dev * 100, conf))
        }
        // Hinglish: both are usable; keep en-IN (Latin) unless it looks unsure.
        if conf < 0.5 && dev >= 0.5 { return Pick(text: h, hindi: true, reason: String(format: "en-IN unsure (%.2f)", conf)) }
        return Pick(text: e, hindi: false, reason: String(format: "en-IN kept (conf %.2f, Devanagari %.0f%%)", conf, dev * 100))
    }
}
