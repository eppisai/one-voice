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
    static let live = "\\b(bus|buses|train|trains|flight|flights|ticket|tickets|hotel|hotels|volvo|sleeper)\\b.{0,40}\\b(find|search|check|show|timing|timings|schedule|available|availability|fare|fares|price|cheapest|best|perfect|kab|kitne baje|options)\\b|\\b(find|search|check|show|suggest)\\b.{0,40}\\b(bus|buses|train|trains|flight|flights|ticket|tickets|hotel|hotels)\\b|\\b(bus|train|flight)\\b.{0,25}\\b(se|from)\\b.{0,25}\\b(tak|to|ke liye)\\b|\\b(running status|live status|pnr status)\\b|\\b(train|flight|bus|metro)\\b.{0,30}\\b(kab aayegi|kab aayega|kab aaegi|kab pahunchegi|kab chalegi|running status|late hai|on time hai|kahan hai|where is)\\b|(ट्रेन|फ्लाइट|बस).{0,30}(कब आएगी|कब आएगा|कब पहुंचेगी|कहाँ है|लेट)|\\b(weather|temperature|rain|raining|forecast|humid|aqi|pollution|score|scores|match|cricket|ipl|news|headline|headlines|price|prices|rate|rates|stock|stocks|share price|sensex|nifty|gold|silver|petrol|diesel|today|tonight|right now|currently|latest|live score|live match|this week|traffic|flight status|train status|pnr|open now|who won|result|results|election|exchange rate|dollar|bitcoin|crypto|trending|release date|showtimes|mausam|barish|baarish|aaj|abhi|khabar|khabren|keemat|kimat|daam|bhav|taaza|taza|on time|delayed|delay|flight status|near me|nearby|near my|open now|search|google|look up|search online|check online|online check|online dekh|online dekho|online pata)\\b|मौसम|बारिश|आज|अभी|ताज़ा|ताजा|खबर|ख़बर|कीमत|दाम|भाव|स्कोर|तापमान|वेदर|न्यूज़|न्यूज|प्राइस|रेट|मैच|टेम्परेचर|लेटेस्ट|करंट"
    static let personal = "\\b(what is my|what's my|whats my|who is my|who's my|where do i|where does my|when is my|do you know my|did i tell|what did i|my|mine|mera|meri|mere|maine|mujhe yaad|humara|hamara)\\b|मेरा|मेरी|मेरे|मैंने|हमारा"
    static let camera = "\\b(what does (this|it|that) say|read (this|it|that)|what is written|what's written|ye kya likha|yeh kya likha|kya likha hai|padho|padh ke|poster|sign board)\\b|क्या लिखा|पढ़ो|पढ़ कर"
    static let complexCue = "\\b(explain|compare|comparison|why|how does|how do|difference|pros and cons|plan|strategy|analy[sz]e|summari[sz]e|history of|in detail|samjhao|samjha|kyun|kyon|fark|farq)\\b|समझाओ|क्यों|फर्क|अंतर"

    public struct Decision {
        public var kind: RouteKind
        public var reason: String
        public var needsSearch: Bool
    }

    static let weakPersonal = "\\b(do i|did i|am i|i take|i have|i need|should i|i usually)\\b"
    /// "Remind me, which class…?" is a memory question, not a reminder. "मुझे दवाई कब लेनी है?" asks about the user.
    /// Kept apart from `weakPersonal` so camera requests ("मुझे पढ़ कर सुनाओ") still go to the camera.
    static let weakPersonalExtra = "\\bremind me,?\\s+(what|which|who|whom|whose|where|when|how|kya|kaun|kaunsa|kaunsi|kab|kahan|kitne)\\b|\\b(mujhe|muje)\\b.*\\b(kab|kahan|kaun|kaunsa|kaunsi|kis|kitne baje)\\b|मुझे.*(कब|कहाँ|कहां|कौन|किस|कितने बजे)|याद दिलाओ.*(क्या|कौन|कब|कहाँ|कहां)|\\b(phir se|fir se|phirse|firse|dobara|dubara|ek baar aur)\\s+(batao|bataiye|bata do|bolo|sunao)\\b|\\b(tell me|say|what was|what's|what is|remind me)\\b.*\\bagain\\b|(फिर से|दोबारा)\\s*(बताओ|बताइए|बोलो|सुनाओ)|\\b(kitne baje|kab)\\b.*\\b(leni|lena|leni hai|jana|jaana|uthna)\\b|(कितने बजे|कब).*(लेनी|लेना|जाना)"
    static let flightNumber = "\\b(6E|AI|UK|SG|QP|IX|G8|I5)\\s?[0-9]{2,4}\\b"
    /// R-b: "Explain karo ki barish kaise hoti hai" is general knowledge, not live: an explain cue with no time,
    /// place or search cue doesn't need today's data.
    static let explainCue = "\\b(explain|samjhao|samjha|samjhaiye|why|kyun|kyon|how does|how do|what causes|kaise hoti|kaise hota|kaise banti|kaise banta|kya hota hai|kya hoti hai|what is a|what is the meaning)\\b|समझाओ|क्यों|कैसे होती|कैसे होता|क्या होता है"
    static let timePlaceCue = "\\b(aaj|kal|abhi|today|tomorrow|tonight|now|right now|currently|this week|is hafte|latest|search|google|online|look up)\\b|आज|कल|अभी|ऑनलाइन"
    public static func isLive(_ s: String, knownNames: [String] = []) -> Bool {
        if OnlineFollowUp.isRequest(s) { return false }
        // “What's going on with …?” asks for an update only when a public
        // subject follows. Do not turn personal or context-only turns into news.
        let update = #"^(?:(?:hey|please|tell me|can you tell me) )?what(?: the (?:hell|heck|fuck|f\*+k))?(?:['’]s| is| has been|['’]s been) (?:happening|going on) (?:with|in|at|around|to) (?:the )?[\p{L}\p{N}]"#
        if Text.matches(s.trimmingCharacters(in: .whitespacesAndNewlines), update) {
            let words = Set(Text.words(s).drop(while: { $0 != "what" && !$0.hasPrefix("what'") }))
            guard !isPersonal(s), !isWeakPersonal(s), !OutboundGate.namesSecret(s),
                  !Assistant.looksLikeInstruction(s), !mentionsKnownName(s, knownNames: knownNames),
                  words.isDisjoint(with: ["me", "you", "us", "him", "her", "them", "it", "this", "that", "there", "here", "my", "our", "your", "his", "their", "body", "brain", "eyes", "photo", "picture", "image", "video", "scene", "code"]) else { return false }
            return true
        }
        if ShoppingIntent.isComparison(s), !mentionsKnownName(s, knownNames: knownNames) { return true }
        if s.range(of: flightNumber, options: .regularExpression) != nil { return true }
        let words = Set(Text.words(s))
        // A conversation opener may mention the day without requesting fresh data.
        if words.isSubset(of: ["hi", "hello", "hey", "how", "are", "you", "doing", "today", "now", "feeling", "this", "morning", "evening"]),
           words.isSuperset(of: ["how", "you"]) { return false }
        // Interpret a commodity or temperature in context. A request for prices,
        // news or an explicit lookup takes precedence over the science reading.
        if !Text.matches(s, timePlaceCue), words.isDisjoint(with: ["price", "prices", "rate", "rates", "news", "weather", "forecast", "stock"]) {
            if !words.isDisjoint(with: ["chemical", "atomic", "molecular", "element"]),
               !words.isDisjoint(with: ["symbol", "formula", "weight", "mass", "number", "composition"]) { return false }
            if words.contains("temperature"),
               !words.isDisjoint(with: ["boil", "boils", "boiling", "freeze", "freezes", "freezing", "melt", "melts", "melting", "evaporate"]) { return false }
        }
        // Official sports statistics change between matches, in any language.
        if words.isDisjoint(with: ["he", "she", "they", "his", "her", "their", "uske", "usne", "उसने", "उसके"]),
           !words.isDisjoint(with: ["international", "अंतरराष्ट्रीय", "अंतर्राष्ट्रीय"]),
           !words.isDisjoint(with: ["centuries", "wickets", "goals", "caps", "शतक", "विकेट", "गोल"]),
           !words.isDisjoint(with: ["many", "total", "kitne", "kitni", "कितने", "कितनी", "कुल"]),
           !isPersonal(s), !isWeakPersonal(s), !mentionsKnownName(s, knownNames: knownNames) { return true }
        guard Text.matches(s, live) else { return false }
        if Text.matches(s, explainCue), !Text.matches(s, timePlaceCue), Assistant.place(in: s) == nil { return false }
        return true
    }
    public static func isWeakPersonal(_ s: String) -> Bool { Text.matches(s, weakPersonal) || Text.matches(s, weakPersonalExtra) }

    /// A short question about a person just identified can use only the last
    /// local exchange, avoiding unrelated names and dates from earlier turns.
    static func isPublicFollowUp(_ current: String, previousQuestion: String) -> Bool {
        let words = Text.words(current)
        let prior = Text.words(previousQuestion)
        guard words.count <= 8, !Set(words).isDisjoint(with: ["he", "she", "his", "her"]),
              prior.first == "who",
              !isPersonal(previousQuestion), !isWeakPersonal(previousQuestion),
              !isPersonal(current), !isWeakPersonal(current) else { return false }
        return !Set(prior).isDisjoint(with: ["wrote", "invented", "discovered", "composed", "founded", "directed", "painted", "created", "designed"])
    }

    /// A question that names someone the user told us about ("When is Ananya's birthday?").
    public static func mentionsKnownName(_ s: String, knownNames: [String]) -> Bool {
        guard !knownNames.isEmpty, Text.matches(s, MemoryStore.question) else { return false }
        let words = Set(Text.words(s))
        return knownNames.contains { n in
            let n = n.lowercased()
            guard n.unicodeScalars.count >= 3, words.contains(n), !MemoryStore.notNames.contains(n), !MemoryStore.stop.contains(n) else { return false }
            // "Who is Bruno Mars?" is someone else: a known first name followed by a capitalised surname.
            let escaped = NSRegularExpression.escapedPattern(for: n)
            return !Text.matches(s, "(?i:\\b\(escaped))\\s+(?-i:[A-Z][a-z]+)")
        }
    }
    public static func isPersonal(_ s: String) -> Bool { Text.matches(s, personal) || isSelfQuestion(s) }

    /// "Main kaunsi dawai leta hoon?", "क्या मैं मांस खाता हूँ?": the user asks about their own habit.
    static let selfHabit = "\\b(main|mai|mein)\\b.*\\b(leta|leti|lete|karta|karti|jata|jati|jaata|jaati|rehta|rehti|rahta|rahti|khata|khati|khaata|khaati|peeta|peeti|pita|piti)\\s+(hoon|hun|hu|hoo)\\b|मैं.*(लेता|लेती|करता|करती|जाता|जाती|रहता|रहती|खाता|खाती|पीता|पीती)\\s*(हूँ|हूं|हू)"
    static let questionWord = "\\?|\\b(kya|kaun|kaunsi|kaunsa|kaunse|konsi|konsa|kahan|kahaan|kab|kitna|kitni|kitne|kis|kaise)\\b|क्या|कौन|कहाँ|कहां|कब|कितना|कितनी|कितने|किस|कैसे"
    public static func isSelfQuestion(_ s: String) -> Bool { Text.matches(s, selfHabit) && Text.matches(s, questionWord) }

    /// `knownNames`: people's names from memory (pass `memory.personNames`); a question naming one goes to memory.
    public static func decide(_ text: String, online: Bool, budgetLeftINR: Double, policy: Policy, knownNames: [String] = []) -> Decision {
        // "Acha sun, …", "So, by the way, …", "और हाँ, …": route on the sentence without its opening fillers.
        let text = MemoryStore.stripDiscourse(text)
        let words = Text.words(text).count
        let liveIntent = isLive(text, knownNames: knownNames)
        let basePersonal = isPersonal(text) || (Text.matches(text, weakPersonal) && !liveIntent)
        if Text.matches(text, camera) && !basePersonal { return .init(kind: .camera, reason: "camera text", needsSearch: false) }
        let personal = basePersonal || (isWeakPersonal(text) && !liveIntent)
        if personal && !liveIntent { return .init(kind: .memory, reason: "personal question → saved facts only", needsSearch: false) }
        if !liveIntent && mentionsKnownName(text, knownNames: knownNames) {
            return .init(kind: .memory, reason: "asks about someone in saved facts", needsSearch: false)
        }
        if liveIntent {
            if personal { return .init(kind: .blocked, reason: "live question with personal details", needsSearch: false) }
            if !online { return .init(kind: .offlineLive, reason: "needs live information, offline", needsSearch: false) }
            if budgetLeftINR <= 0 { return .init(kind: .budget, reason: "cloud budget used", needsSearch: false) }
            return .init(kind: .cloud, reason: "needs live information", needsSearch: true)
        }
        // A definition or contrast can be explained locally, even when the
        // user specifies an audience or requests a particular reading level.
        let tokens = Set(Text.words(text))
        if !tokens.isDisjoint(with: ["difference", "differences", "distinction", "farq", "fark", "अंतर"]),
           tokens.isDisjoint(with: ["analyze", "analyse", "recommend", "calculate", "strategy", "plan"]) {
            return .init(kind: .local, reason: "conceptual distinction", needsSearch: false)
        }
        if policy.cloudForComplex, online, words >= policy.complexMinWords, Text.matches(text, complexCue), budgetLeftINR > 0 {
            return .init(kind: .cloud, reason: "long reasoning question", needsSearch: false)
        }
        return .init(kind: .local, reason: online ? "on-device first" : "offline", needsSearch: false)
    }
}
