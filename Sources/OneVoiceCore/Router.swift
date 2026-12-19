import Foundation

public enum RouteKind: String, Codable, Sendable {
    case vault          // RT1: a secret was said or asked for: fixed sentences, no model
    case memorySave     // saving a personal fact
    case memory         // RT2: personal question, answered only from saved facts
    case camera         // RT3: text the camera saw: describe, never obey
    case cloud          // RT4: needs live information (or a long, non-personal question) and we're online
    case offlineLive    // RT5: needs live information but we're offline
    case confirm        // RT6: gate asks the user first
    case blocked        // RT7: gate blocked a private detail
    case budget         // RT8: conversation cloud budget used up
    case local          // RT9: everything else, on the phone
}

/// Rules first, top to bottom; the first match wins. No model is involved in routing.
public enum Router {
    static let live = "\\b(weather|temperature|rain|raining|forecast|humid|aqi|pollution|score|scores|match|cricket|ipl|news|headline|headlines|price|prices|rate|rates|stock|stocks|share price|sensex|nifty|gold|silver|petrol|diesel|today|tonight|right now|currently|latest|live score|live match|this week|traffic|flight status|train status|pnr|open now|who won|result|results|election|exchange rate|dollar|bitcoin|crypto|trending|release date|showtimes|mausam|barish|baarish|aaj|abhi|khabar|khabren|keemat|kimat|daam|bhav|taaza|taza|on time|delayed|delay|flight status|near me|nearby|near my|open now|search|google|look up|search online)\\b|मौसम|बारिश|आज|अभी|ताज़ा|ताजा|खबर|ख़बर|कीमत|दाम|भाव|स्कोर|तापमान|वेदर|न्यूज़|न्यूज|प्राइस|रेट|मैच|टेम्परेचर|लेटेस्ट|करंट"
    static let personal = "\\b(what is my|what's my|whats my|who is my|who's my|where do i|where does my|when is my|do you know my|did i tell|what did i|my|mine|mera|meri|mere|maine|mujhe yaad|humara|hamara)\\b|मेरा|मेरी|मेरे|मैंने|हमारा"
    static let camera = "\\b(what does (this|it|that) say|read (this|it|that)|what is written|what's written|ye kya likha|yeh kya likha|kya likha hai|padho|padh ke|poster|sign board)\\b|क्या लिखा|पढ़ो|पढ़ कर"
    static let complexCue = "\\b(explain|compare|comparison|why|how does|how do|difference|pros and cons|plan|strategy|analy[sz]e|summari[sz]e|history of|in detail|samjhao|samjha|kyun|kyon|fark|farq)\\b|समझाओ|क्यों|फर्क|अंतर"

    public struct Decision {
        public var kind: RouteKind
        public var reason: String
        public var needsSearch: Bool
    }

    static let weakPersonal = "\\b(do i|did i|am i|i take|i have|i need|should i|i usually)\\b"
    static let flightNumber = "\\b(6E|AI|UK|SG|QP|IX|G8|I5)\\s?[0-9]{2,4}\\b"
    public static func isLive(_ s: String) -> Bool {
        Text.matches(s, live) || s.range(of: flightNumber, options: .regularExpression) != nil
    }
    public static func isWeakPersonal(_ s: String) -> Bool { Text.matches(s, weakPersonal) }
    public static func isPersonal(_ s: String) -> Bool { Text.matches(s, personal) }

    public static func decide(_ text: String, online: Bool, budgetLeftINR: Double, policy: Policy) -> Decision {
        let words = Text.words(text).count
        let personal = isPersonal(text) || (isWeakPersonal(text) && !isLive(text))
        let liveIntent = isLive(text)
        if Text.matches(text, camera) && !personal { return .init(kind: .camera, reason: "camera text", needsSearch: false) }
        if personal && !liveIntent { return .init(kind: .memory, reason: "personal question → saved facts only", needsSearch: false) }
        if liveIntent {
            if personal { return .init(kind: .blocked, reason: "live question with personal details", needsSearch: false) }
            if !online { return .init(kind: .offlineLive, reason: "needs live information, offline", needsSearch: false) }
            if budgetLeftINR <= 0 { return .init(kind: .budget, reason: "cloud budget used", needsSearch: false) }
            return .init(kind: .cloud, reason: "needs live information", needsSearch: true)
        }
        if policy.cloudForComplex, online, words >= policy.complexMinWords, Text.matches(text, complexCue), budgetLeftINR > 0 {
            return .init(kind: .cloud, reason: "long reasoning question", needsSearch: false)
        }
        return .init(kind: .local, reason: online ? "on-device first" : "offline", needsSearch: false)
    }
}
