import Foundation

/// Recognizes a reference to the previous public question. This never chooses
/// the previous turn or grants permission to send it. Keep all subject words,
/// quoted text and extra clauses so a fresh question cannot match by accident.
public enum OnlineFollowUp {
    public static func isRequest(_ text: String) -> Bool { intent(text) != nil }
    public static func isComplaint(_ text: String) -> Bool { intent(text) == .complaint }

    // English sometimes comes back phonetically spelled in Devanagari.
    // This narrow form can request a topic or a preview, never approve it.
    static func transliteratedSearch(_ text: String) -> Bool {
        Text.matches(Text.words(text).joined(separator: " "),
            #"^(?:(?:यू (?:हैव|कैन|नीड)(?: टू)?|कैन यू|कुड यू|प्लीज|प्लीज़) )+(?:सर्च|चेक|वेरिफाई)(?: इट| दिस| दैट)? ऑनलाइन$"#)
    }

    private enum Intent { case command, complaint }

    private static let web = "(?:online|on (?:the )?(?:web|internet|google)|the (?:web|internet)"
        + "|(?:on )?(?:(?:a|the|some) )?news (?:websites?|sites?|sources?|portals?|channels?))"
    private static let item = "(?:it|that|this)"
    private static let action = "(?:(?:check|verify|find out)(?: \(item))? \(web)"
        + "|search(?: for)? \(item)(?: \(web))?|search \(web)(?: for \(item))?"
        + "|look \(item) up(?: \(web))?|look up \(item)(?: \(web))?"
        + "|google \(item)|look online|do a web search)"
    private static let why = "(?:why (?:didn'?t you|did you not|don'?t you|won'?t you)"
        + "|how come you didn'?t|you didn'?t|did you)"

    private static let reference = "(?:(?:isko|usko|ise|usey|isse|इसे|उसे|इसको|उसको) )?"
    private static let online = "(?:online|ऑनलाइन|(?:google|internet|गूगल|इंटरनेट) (?:pe|par|पर|पे))"
    private static let check = "(?:check|search|चेक|सर्च)"
    private static let whyNot = "(?:kyu|kyun|kyon|क्यों|क्यूँ) (?:nahi|nahin|nhi|नहीं|नही)"
    private static let hindiComplaint = "(?:(?:aapne|aap ne|tumne|tum ne|आपने|तुमने) )?"
        + reference + online + " (?:(?:\(check) )?\(whyNot)|\(whyNot) \(check))"
        + " (?:kiya|ki|kara|dekha|dhunda|dhoondha|किया|की|करा|देखा|खोजा|ढूँढा)(?: (?:phir|फिर))?"
    private static let doIt = "(?:karo|kar do|kar lo|kijiye|kar ke batao|karke batao|करो|कर दो|कर लो|कीजिए|करके बताओ)"
    private static let hindiCommand = reference + "(?:"
        + online + " (?:\(check) \(doIt)|dekho|dekh lo|dekh ke batao|dhundo|dhoondho|देखो|देख लो|देख के बताओ|खोजो|ढूँढो)"
        + "|(?:google|search|गूगल|सर्च) \(doIt))"

    // A spoken request may ask for verification in a second clause. Match the
    // whole clause, including disfluencies, rather than discarding its subject.
    private static let lead = "(?:(?:alright|all right|okay|ok|well|so|now|then|please|just|can you|could you|would you|you (?:have|need|ought)(?: to)?|you can|you should) ){0,5}"
    private static let referent = "(?:what you (?:just said|said|are saying|told me)|what you're saying|your (?:last |previous )?answer|that|this|it)"
    private static let truth = "(?:\(referent) (?:is|was)|(?:that|it)'s|you(?:'re| are)) (?:actually )?(?:correct|right|true|accurate)(?: or not)?"
    private static let verify = "(?:(?:and )?(?:then )?(?:answer(?: me)? |tell me )?"
        + "(?:you (?:can|could) )?(?:(?:verify|verified|check|confirm|double check) (?:a )?(?:right )?)?"
        + "(?:(?:that|whether|if) )?\(truth))"
    private static let spoken = "^\(lead)(?:\(action)(?: (?:\(verify)|(?:and )?(?:then )?(?:answer(?: me)?|tell me|verify it)))?"
        + "|(?:check|verify|confirm) (?:\(referent)|(?:whether|if) \(truth)) \(web))(?: please)?$"

    private static func intent(_ text: String) -> Intent? {
        guard !text.isEmpty, text.count <= 160 else { return nil }
        if transliteratedSearch(text) { return .command }
        let phrase = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let s = Text.replace(phrase, #"[.?!।]+$"#, with: "")
        // A retrospective question is never itself an approval, including
        // "kyun nahi" where the negation belongs to the previous turn.
        if Text.matches(s, "^(?:\(why) \(action)(?:,? (?:then|yet|though))?|\(hindiComplaint))$") {
            return .complaint
        }
        // "correct or not" questions the answer, not permission. Only the
        // complete verification grammar accepts it. A refusal never matches.
        let spokenPhrase = Text.replace(s, #",\s+"#, with: " ")
        if Text.matches(spokenPhrase, spoken) { return .command }
        // Repeated fillers are common when asking the assistant to verify
        // its previous answer. No subject is present to search directly.
        if Text.matches(spokenPhrase, #"^(?:please |just )?(?:search|check|look) (?:it up |that )?online (?:if you ){1,3}(?:don't|do not|dont) know(?: something| the answer| it| that)?$"#) {
            return .command
        }
        guard !Text.isNo(s) else { return nil }
        let prefix = "(?:(?:then|now|toh|to|phir|fir|तो|फिर),? )?(?:(?:can|could|would) you )?"
            + "(?:(?:please|zara|jara|कृपया|ज़रा|जरा),? )?"
        let suffix = "(?:,? (?:then|now|again|for me|phir|fir|फिर))?(?:,? please)?"
        return Text.matches(s, "^\(prefix)(?:\(action)|\(hindiCommand))\(suffix)$") ? .command : nil
    }
}
