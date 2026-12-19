import Foundation

/// A camera action needs an entire spoken command. Preserve quotes, negation,
/// object names and additional clauses so none can be discarded during matching.
public enum VoiceCameraCommand {
    private static let commands: Set<String> = [
        "capture this", "capture that", "capture it", "take a photo", "take a picture",
        "take a photo of this", "take a picture of this", "look at this", "look at that",
        "read this", "read that", "read it", "read this aloud",
        "what do you see", "what can you see", "what's in front of me", "what is in front of me",
        "what is this", "what's this", "what is that", "what's that",
        "what does this say", "what does that say", "what does it say",
        "ye kya hai", "yeh kya hai", "ye kya likha hai", "yeh kya likha hai",
        "kya dikh raha hai", "kya dikhta hai", "dekh ke batao", "isko dekho",
        "photo lo", "photo le lo", "photo khicho", "photo kheencho",
        "isko padho", "ise padho", "padh ke batao", "isko padh ke batao",
        "ये क्या है", "यह क्या है", "ये क्या लिखा है", "यह क्या लिखा है",
        "क्या दिख रहा है", "क्या दिखता है", "देख के बताओ", "इसे देखो", "इसको देखो",
        "फोटो लो", "फ़ोटो लो", "फोटो ले लो", "फ़ोटो ले लो", "फोटो खींचो", "फ़ोटो खींचो",
        "इसको पढ़ो", "इसे पढ़ो", "पढ़ के बताओ", "इसको पढ़ के बताओ", "इसे पढ़कर बताओ"
    ]

    // Also accept a transcript where the listener has already removed the wake phrase.
    private static let wake = [
        "hey bandhu", "hi bandhu", "ok bandhu", "okay bandhu", "hello bandhu",
        "hey bandu", "hey bondhu", "hey bundhu", "hey band who", "hey bun do", "hey bandoo",
        "bandhu", "bandu", "bondhu", "bundhu", "bandhoo", "bandoo", "bandho",
        "हे बंधु", "बंधु", "बन्धु", "बंधू", "बंदु", "बांधु",
        "hey one voice", "hi one voice", "ok one voice", "okay one voice",
        "hey wan voice", "hey won voice", "hey van voice", "hey onevoice", "hey 1 voice",
        "one voice", "onevoice", "1 voice", "हे वन वॉइस", "वन वॉइस", "वन वॉयस"
    ]
    private static let polite = [
        "could you please", "can you please", "would you please", "please can you", "please could you",
        "could you", "can you", "would you", "please", "zara", "jara", "कृपया", "ज़रा", "जरा", "प्लीज़"
    ]

    // Even if the preferred recognizer dropped a negation, either original
    // transcript can veto capture. A second transcript cannot authorize it.
    private static let veto: Set<String> = [
        "no", "nope", "never", "not", "don't", "dont", "cannot", "can't", "cant",
        "cancel", "stop", "avoid", "mat", "nahi", "nahin", "na", "nhi",
        "मत", "न", "ना", "नहीं", "नही", "मना", "रुको", "डोंट", "डोन्ट", "नेवर"
    ]

    public static func matches(_ text: String, en: String, hi: String) -> Bool {
        guard matches(text) else { return false }
        return [en, hi].allSatisfy { alternative in
            let words = Text.words(alternative.replacingOccurrences(of: "’", with: "'"))
            return veto.isDisjoint(with: words)
        }
    }

    public static func matches(_ text: String) -> Bool {
        var phrase = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if let last = phrase.last, ".!?।".contains(last) { phrase.removeLast() }
        if phrase.hasSuffix(" please") {
            phrase.removeLast(" please".count)
            if phrase.last == "," { phrase.removeLast() }
        }
        for prefixes in [wake, polite] {
            for prefix in prefixes {
                guard phrase.hasPrefix(prefix) else { continue }
                var rest = phrase.dropFirst(prefix.count)
                if rest.first == "," { rest = rest.dropFirst() }
                guard rest.first == " " else { continue }
                phrase = String(rest.dropFirst())
                break
            }
        }
        return commands.contains(phrase)
    }
}
