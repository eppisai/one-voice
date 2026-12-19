import Foundation

/// The on-phone model (Gemma via llama.cpp on the phone; llama-server on the Mac for evals).
public protocol LocalLLM: AnyObject {
    func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String
    /// Output locked to a GBNF grammar (used by the isolated secret check). Must not disturb the conversation's cache.
    func complete(prompt: String, maxTokens: Int, grammar: String) async throws -> String
    /// A one-off prompt (for example the follow-up rewrite) that must not disturb the conversation's cache.
    func completeIsolated(prompt: String, maxTokens: Int) async throws -> String
    /// Self-check answer: `prompt` ends with "<|turn>model\n". The reply must start with the grammar-locked label
    /// "[answer] " or "[escalate]". Escalate → (true, ""), nothing streamed. Answer → (false, text without the label),
    /// streamed through onToken. One pass on the conversation's cache: no extra call.
    func completeRouted(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> (escalate: Bool, text: String)
}

public extension LocalLLM {
    func complete(prompt: String, maxTokens: Int, grammar: String) async throws -> String {
        try await complete(prompt: prompt, maxTokens: maxTokens, onToken: nil)
    }
    func completeIsolated(prompt: String, maxTokens: Int) async throws -> String {
        try await complete(prompt: prompt, maxTokens: maxTokens, onToken: nil)
    }
    /// Fallback in two calls (used on the Mac eval server): the label under a grammar, then the answer after a prefilled label.
    func completeRouted(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> (escalate: Bool, text: String) {
        let label = try await complete(prompt: prompt, maxTokens: 8, grammar: Prompts.routeGrammar)
        if label.contains("escalate") { return (true, "") }
        return (false, try await complete(prompt: prompt + Prompts.answerLabel, maxTokens: maxTokens, onToken: onToken))
    }
}

public struct Turn: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var user: String            // masked
    public var reply: String           // masked
    public var route: RouteKind
    public var lang: ReplyLang
    public var costINR: Double
    public var ms: Int
}

public struct Reply: Sendable {
    public var text: String            // what to speak
    public var display: String         // what to show (secrets masked)
    public var userDisplay: String     // the user's words, masked
    public var route: RouteKind
    public var reason: String
    public var lang: ReplyLang
    public var costINR: Double
    public var supportingFactIDs: [UUID] = []
    public var spokeEarly: Bool        // the first sentence was already streamed
    /// R1: a saved secret to show on screen only (after Face ID). Never spoken, never in `text`, `display`, a Turn or the log.
    public var reveal: (label: String, value: String)? = nil
}

/// Orchestrates one turn: redact → save / route → answer on the phone or the cloud → check the output.
public final class Assistant {
    public var policy: Policy
    /// The home-city setting from policy.json; a city the user said they live in overrides it per turn.
    lazy var defaultHomeCity: String = policy.homeCity
    public let llm: LocalLLM
    public var cloud: CloudService?
    public let vault: VaultStore
    public let memory: MemoryStore
    public var isOnline: () -> Bool
    public var headsetConnected: () -> Bool = { false }
    /// R1/R10: asks the phone's owner to prove it is them (Face ID, or the passcode) before a secret is shown or
    /// everything is forgotten. The argument is the reason shown to the user. Nil means not verified.
    public var authenticate: ((String) async -> Bool)?
    /// Called just before a cloud request, so the app can speak a short filler in the same voice.
    public var onCloudStart: ((ReplyLang) -> Void)?
    /// Diagnostics for the app log (for example the secret check's latency).
    public var onEvent: (([String: Any]) -> Void)?

    public private(set) var turns: [Turn] = []
    public private(set) var cloudLog: [CloudLogEntry] = []
    public private(set) var totalCostINR = 0.0
    private let redactor: SecretRedactor
    private var pendingCloud: CloudOffer?
    private var pendingReveal: String?
    private var pendingForget: [UUID]?
    private var pendingForgetAll = false
    private var pendingReplace: (text: String, old: UUID)?
    private var lastCloudPlace: String?
    // Public city names are normally excluded from the fact-matching gate. A
    // destination learned from personal conversation needs the same consent as a fact.
    private var privatePlaceWords = Set<String>()
    private var outboundMemoryValues: [String] { memory.salientValues + Array(privatePlaceWords) }
    private static let locationReference = #"\b(there|wahan|wahaan|vahan|udhar|that place|that city|us jagah|us shehar)\b|वहाँ|वहां|उस शहर"#
    private func resolvedLocation(_ question: String) -> String {
        guard let place = lastCloudPlace, Self.place(in: question) == nil,
              Text.matches(question, Self.locationReference) else { return question }
        return Text.replace(question, Self.locationReference, with: "in \(place)")
    }
    static let knownPlaces = ["Bengaluru","Bangalore","Mumbai","Delhi","New Delhi","Chennai","Hyderabad","Pune","Kolkata","Ahmedabad","Jaipur","Lucknow","Kochi","Goa","Noida","Gurgaon","Gurugram","Chandigarh","Indore","Bhopal","Agra","Patna","Surat","Nagpur","Mysuru","Mysore","Coimbatore","Visakhapatnam","Indiranagar","Koramangala","Whitefield","Andheri","Bandra","Dubai","London","Singapore","New York","India","Karnataka","Maharashtra","Kerala","Tamil Nadu"]
    static let notPlaces: Set<String> = ["Bitcoin","Ethereum","Sensex","Nifty","Gold","Silver","India's","Google","Apple","Netflix","Paytm","PhonePe","HDFC","ICICI","SBI","Amazon","Flipkart","January","February","March","April","May","June","July","August","September","October","November","December","Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday","Hindi","English","Hinglish"]
    /// The last place the user mentioned in any turn (except vault and camera turns), so "there" can be resolved on the phone.
    static func place(in text: String) -> String? {
        for p in knownPlaces where Text.has(" " + text + " ", " " + p.lowercased()) { return p }
        if let re = try? NSRegularExpression(pattern: "\\b(?:in|at|for|from|to|of|mein|se)\\s+([A-Z][a-zA-Z]{2,})"),
           let m = re.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).last {
            let w = (text as NSString).substring(with: m.range(at: 1))
            if !notPlaces.contains(w) { return w }
        }
        return nil
    }
    /// Keep unresolved work in this chat only. No audio or conversation
    /// history is written to a queue file or forwarded to the provider.
    private struct QueuedLookup {
        let id = UUID()
        let question: String
        let lang: ReplyLang
        let needsSearch: Bool
        let secretContext: Bool
        var retryAfter: TimeInterval = 0
        var attempts = 0
    }
    private var lookups: [QueuedLookup] = []
    private var activeLookup: UUID?
    private var lastReplayAt: TimeInterval = 0
    public var waitingToRetry: Bool { !lookups.isEmpty && nextReadyLookup == nil }
    public var needsNewConnection: Bool { !lookups.isEmpty && lookups.allSatisfy { $0.retryAfter.isInfinite } }
    public var pendingLive: (question: String, lang: ReplyLang)? {
        lookups.first.map { ($0.question, $0.lang) }
    }
    public var pendingLiveCount: Int { lookups.count }
    public var canReplayLookup: Bool {
        activeLookup == nil && !awaitingConfirmation && nextReadyLookup != nil
    }
    private var nextReadyLookup: Int? {
        let now = ProcessInfo.processInfo.systemUptime
        return lookups.firstIndex { $0.retryAfter <= now }
    }
    public func connectionRestored() {
        lastReplayAt = 0
        for i in lookups.indices { lookups[i].retryAfter = 0; lookups[i].attempts = 0 }
    }
    public func cancelQueuedSearches() {
        lookups.removeAll()
        activeLookup = nil
    }
    private var lastCloudQuestion: String?
    private var pendingBagComparison: ShoppingIntent.BagComparison?
    private var proposedFacts: (facts: [String], time: TimeInterval)?
    private var tripPlan = TripPlan()
    private var frameStyle = FrameStyle()
    private var frameTopic: String?
    /// First turn included in the model's history; only moves forward, so the cached prefix stays valid.
    private var historyStart = 0
    /// Saved facts as read at the start of this chat (llmFirst system block).
    var llmFirstFacts: [String]?
    /// Changes on every reset, so an answer that arrives after a reset can be recognised as stale.
    public private(set) var conversationID = UUID()

    // MARK: Session-private words (F1b)
    /// Names and capitalised words the user said about themselves this chat, saved or not: privacy must not depend
    /// on the save succeeding. They are stripped from every cloud query and stop automatic escalation.
    public private(set) var sessionPrivate: Set<String> = []
    /// Words from forgotten facts: turns that mention them leave the model's history, and questions about them get "I don't know".
    private var forgottenTerms: Set<String> = []
    var privateNames: [String] { memory.personNames + Array(sessionPrivate) }
    static let firstPerson = "\\b(my|mine|i|i'm|im|i've|me|mera|meri|mere|main|mai|mujhe|humara|hamara|hum)\\b|मेरा|मेरी|मेरे|मैं|मुझे|हमारा"
    static let relationWord = "daughter|son|wife|husband|sister|brother|friend|mom|mother|dad|father|boss|colleague|neighbour|neighbor|uncle|aunt|cousin|beti|beta|behen|bahen|bhai|dost|saheli|maa|mummy|papa|pati|patni|biwi|mausi|chacha|chachi|mama|mami|nana|nani|dada|dadi|bhabhi|padosi"
    /// Common words a recogniser capitalises (sentence starts, Hinglish) that are never private.
    static let commonCaps: Set<String> = ["the","and","but","what","who","whom","whose","how","when","where","which","why","is","are","was","were","do","does","did","can","could","will","would","should","shall","may","might","must","has","have","had","tell","please","remember","remind","save","note","forget","actually","acha","accha","achha","okay","ok","yes","yeah","no","hi","hello","hey","so","also","well","listen","by","way","btw","and","then","now","today","tomorrow","yesterday","this","that","these","those","there","here","it","its","my","mine","our","your","his","her","their","she","he","they","we","you","me","him","them","not","just","only","very","really","also","about","after","before","from","into","with","without","for","of","on","in","at","to","up","out","over","under","again","one","two","three","four","five","six","seven","eight","nine","ten","yaad","rakhna","rakh","lo","mera","meri","mere","main","mai","mujhe","hum","humara","hamara","aap","aapka","aapki","tum","tera","teri","woh","wo","vo","yeh","ye","uska","uski","unka","unki","kya","kaun","kaunsa","kaunsi","kab","kahan","kaise","kaisa","kaisi","kitna","kitni","kitne","hai","hain","tha","thi","the","ho","hoon","hun","ka","ki","ke","ko","se","mein","par","pe","aur","ya","bhi","toh","to","nahi","na","haan","ji","sun","suno","dekho","arre","yaar","ek","baat","naam","name","office","school","college","home","ghar","doctor","dawai","medicine","birthday","pin","otp","password","bank","upi","atm","wifi","wi-fi","email","phone","number","weather","mausam","score","news","price","train","flight","metro","bus","city","india","indian","english","hindi","hinglish","monday","tuesday","wednesday","thursday","friday","saturday","sunday","january","february","march","april","june","july","august","september","october","november","december","ai","app","google","search","online","check"]
    static let publicFigures = ["Sachin Tendulkar","Rabindranath Tagore","Mahatma Gandhi","Indira Gandhi","Narendra Modi","Virat Kohli","MS Dhoni","Albert Einstein","Isaac Newton","APJ Abdul Kalam","Shah Rukh Khan","Amitabh Bachchan","Lata Mangeshkar","Jawaharlal Nehru","Rohit Sharma","Elon Musk"]

    static let storedAttribute = "\\b(what|what's|whats|where|when|who|who's|which|how old|how many|how much)\\b.{0,25}\\b(my|mine)\\b|\\b(what|where|when|who|which)\\s+(do|did|does)\\s+(i|my)\\b|\\bdo i (take|have|eat|like|live|work|study|drink|use)\\b|\\b(mera|meri|mere|mujhe)\\b.{0,40}\\b(kya|kahan|kahaan|kab|kaun|kaunsa|kaunsi|kitna|kitni|kitne|kis)\\b|(मेरा|मेरी|मेरे|मुझे).{0,40}(क्या|कहाँ|कहां|कब|कौन|कितन|किस)|\\b(did i tell|have i told|remind me|do you know my|tell me my|what did i|mere baare|about me|phir se batao|dobara batao)\\b|मेरे बारे|\\b(main|mai)\\b.*\\b(hoon|hun)\\b"
    static let adviceCue = "\\b(what should i|how do i|how can i|how to|should i|what can i|kya karu|kya karun|kya karoon|kya karna chahiye|kaise karu|kaise karun|kaise hataun|kaise|tips|advice|upay)\\b|क्या करूँ|क्या करूं|कैसे करें|कैसे"

    /// "Mera 4829 hai", "मेरा में 489 है", "my 604917": a first-person statement whose only content is a 3–8 digit number.
    static func bareNumber(_ raw: String) -> (value: String, masked: String)? {
        guard Text.matches(raw, firstPerson), !raw.contains("?"), !Text.matches(raw, MemoryStore.question) else { return nil }
        let norm = NumberNormalizer.normalize(raw, secretContext: true)
        let runs = NumberNormalizer.digitRuns(norm).filter { (3...8).contains($0.count) }
        guard runs.count == 1, let run = runs.first else { return nil }
        let filler = "^(my|mera|meri|mere|main|mai|i|i'm|is|am|hai|hain|hoon|hun|tha|thi|the|ka|ki|ke|mein|naya|new|wala|wali|yeh|ye|this|it|ok|okay|acha|haan|number|no|code|pe|pay|pen|bin|been|पे|पेन|बिन|नंबर|कोड|मेरा|मेरी|मेरे|मैं|में|है|हैं|हूँ|था|का|की|के|यह|नया)$"   // "पे"/"pen" = a misheard PIN
        let rest = Text.words(Text.replace(norm, "[0-9]+", with: " ")).filter { !Text.matches($0, filler) }
        guard rest.isEmpty else { return nil }
        // Mask the number in whatever form it was said (digits, words in any script).
        var masked = norm.replacingOccurrences(of: run, with: String(repeating: "•", count: run.count))
        if Text.hasDevanagari(raw) == false, raw.contains(run) { masked = raw.replacingOccurrences(of: run, with: String(repeating: "•", count: run.count)) }
        return (run, masked)
    }

    /// Rough Devanagari → Latin for matching names only ("कबीर" → "kabir", "मेहर" → "mehar").
    static func latinize(_ word: String) -> String {
        let cons: [Character: String] = ["क": "k", "ख": "kh", "ग": "g", "घ": "gh", "च": "ch", "छ": "chh", "ज": "j", "झ": "jh", "ट": "t", "ठ": "th", "ड": "d", "ढ": "dh",
            "ण": "n", "त": "t", "थ": "th", "द": "d", "ध": "dh", "न": "n", "प": "p", "फ": "f", "ब": "b", "भ": "bh", "म": "m", "य": "y", "र": "r", "ल": "l",
            "व": "v", "श": "sh", "ष": "sh", "स": "s", "ह": "h"]
        let vowels: [Character: String] = ["अ": "a", "आ": "a", "इ": "i", "ई": "i", "उ": "u", "ऊ": "u", "ए": "e", "ऐ": "ai", "ओ": "o", "औ": "au"]
        let matras: [Character: String] = ["ा": "a", "ि": "i", "ी": "i", "ु": "u", "ू": "u", "े": "e", "ै": "ai", "ो": "o", "ौ": "au", "ं": "n", "ँ": "n"]
        let chars = Array(word.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.value != 0x093C }.map(Character.init))
        var out = ""
        for (i, c) in chars.enumerated() {
            if let v = vowels[c] { out += v }
            else if let m = matras[c] { out += m }
            else if let k = cons[c] {
                out += k
                let next = i + 1 < chars.count ? chars[i + 1] : nil
                if let n = next, matras[n] == nil, n != "्", cons[n] != nil || vowels[n] != nil { out += "a" }
            }
        }
        return out
    }
    /// "Meher eight saal ki hai", "Kavya ka birthday twelve March ko hai", "Nahi nahi, Meher nine saal ki hai":
    /// a statement about a person the user already named is a fact to save (corrections go through the conflict check).
    func namedPersonFact(_ t: String) -> Bool {
        guard !t.contains("?"), !Text.matches(t, MemoryStore.question), !Router.isLive(t),
              Text.matches(t, "\\b(hai|hain|is|was|tha|thi|are)\\b|है|हैं|था|थी"),
              !Text.matches(t, Self.actionIntent) else { return false }
        let names = memory.personNames + Array(sessionPrivate)
        return names.contains { n in n.count >= 3 && (Text.has(" " + t + " ", " " + n.lowercased()) || Text.has(t, n)) }
            || (Text.hasDevanagari(t) && Self.devanagariMentions(t, names: names))
    }
    /// The most recent person the user named (saved names first).
    func lastPerson() -> String? {
        let names = memory.personNames          // saved people only: a capitalised medicine or brand is not a "her"
        for t in turns.reversed() where t.route != .vault {
            if let n = names.first(where: { n in n.count >= 3 && (Text.has(t.reply, n) || Text.has(t.user, n)) }) { return n }
        }
        return nil
    }
    static func devanagariMentions(_ text: String, names: [String]) -> Bool {
        let raw = Text.words(text).filter { Text.hasDevanagari($0) }
        if names.contains(where: { n in raw.contains(n) }) { return true }
        let words = Text.words(text).filter { Text.hasDevanagari($0) && $0.count >= 3 }.map(latinize)
        return names.contains { n in
            let l = n.lowercased()
            return l.count >= 3 && words.contains { $0 == l || (l.count >= 4 && Text.editDistance($0, l) <= 1) }
        }
    }

    /// Text.all ignores case; names need real capitals.
    static func caseSensitive(_ s: String, _ pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    static func isPublicWord(_ w: String) -> Bool {
        commonCaps.contains(w.lowercased()) || knownPlaces.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame })
            || notPlaces.contains(w) || publicFigures.contains(where: { $0.split(separator: " ").contains(Substring(w)) })
    }

    /// A first-person secret and an independent weather question can share
    /// a sentence. A public city in the latter is not a newly introduced name.
    /// This exception never removes an existing memory or session restriction.
    private static let regionalCities: Set<String> = [
        "agartala", "aizawl", "amaravati", "bhubaneswar", "dehradun", "dispur", "gandhinagar",
        "gangtok", "guwahati", "imphal", "itanagar", "jammu", "kohima", "panaji", "raipur",
        "ranchi", "shillong", "shimla", "srinagar", "thiruvananthapuram"
    ]

    /// Records private words from a first-person sentence (secrets already masked).
    func notePrivateWords(_ masked: String) {
        guard Text.matches(masked, Self.firstPerson) else { return }
        var found = Set<String>()
        // "naam Ananya hai", "name is Priya", "नाम अनन्या है" (any script)
        for m in Text.all(masked, "(?:naam|name is|name's|called|नाम)\\s+[^\\s,.?!।]+") {
            if let w = m.split(separator: " ").last.map(String.init), !Self.isPublicWord(w), !Text.matches(w, "^(kya|hai|क्या|है|nahi)$") { found.insert(w) }
        }
        // "my daughter Ananya", "meri beti Ananya", "Ananya meri beti hai", "Ananya is my sister"
        for m in Self.caseSensitive(masked, "\\b(?i:\(Self.relationWord))\\s+[A-Z][a-zA-Z]{2,}") {
            if let w = m.split(separator: " ").last.map(String.init), !Self.isPublicWord(w) { found.insert(w) }
        }
        for m in Self.caseSensitive(masked, "\\b[A-Z][a-zA-Z]{2,}(?=\\s+(?:is my|meri|mera|mere|my|ki|ka|ke)\\b)") where !Self.isPublicWord(m) { found.insert(m) }
        // Only narrow the catch-all for a stand-alone public weather clause.
        // Explicit relationships and names captured above remain protected.
        var publicCity: String?
        if masked.contains("•"),
           let clause = Text.all(masked, #"\b(?:weather|forecast|temperature)\s+(?:in|for|at)\s+[a-z]+(?=\s*[?.!]*\s*$)"#).first,
           let city = Text.words(clause).last, Self.regionalCities.contains(city) {
            publicCity = city
        }
        // "weather today in Sri Lanka": a place after in/at/to/from/near is public when the sentence names no one
        // personal (no my/mera, no relative). "My sister lives in Koramangala" keeps Koramangala private.
        var placeWords = Set<String>()
        if !Text.matches(masked, "\\b(my|mera|meri|mere|our|hamara|uska|uski|unka|unki|his|her)\\b|\\b(?i:\(Self.relationWord))\\b") {
            for m in Self.caseSensitive(masked, "\\b(?:in|at|to|from|near|of)\\s+[A-Z][a-zA-Z]+(?:\\s+[A-Z][a-zA-Z]+)?") {
                for w in m.split(separator: " ").dropFirst() { placeWords.insert(String(w)) }
            }
        }
        for w in Self.caseSensitive(masked, "\\b[A-Z][a-zA-Z]{2,}\\b") where !Self.isPublicWord(w) && w != w.uppercased() && w.lowercased() != publicCity && !placeWords.contains(w) { found.insert(w) }
        // "मेरी बहन रिया", "मेरी माँ सुनीता": the word after a Hindi relation word is a name.
        for m in Text.all(masked, "(?:बहन|भाई|बेटी|बेटा|माँ|मां|मम्मी|पापा|पति|पत्नी|दोस्त|सहेली|मौसी|चाचा|चाची|मामा|मामी|नाना|नानी|दादा|दादी|भाभी)\\s+[^\\s,.?!।]+") {
            if let w = m.split(separator: " ").last.map(String.init), !Text.matches(w, "^(का|की|के|को|ने|है|से|में|और)$") { found.insert(w) }
        }
        if !found.isEmpty {
            sessionPrivate.formUnion(found)
            onEvent?(["event": "session_private", "count": sessionPrivate.count])
        }
    }

    /// F1a: automatic escalation (the phone said "I don't know") never sends a question about a person:
    /// no Devanagari (names can't be told apart), no capitalised name unless public, no third-person or person words.
    func safeToEscalate(_ q: String) -> Bool {
        if Text.hasDevanagari(q) { return false }
        var t = q
        for f in Self.publicFigures { t = t.replacingOccurrences(of: f, with: " ") }
        if Self.caseSensitive(t, "\\b[A-Z][a-zA-Z]{2,}\\b").contains(where: { !Self.isPublicWord($0) }) { return false }
        if Text.matches(q, "\\b(uski|uska|uske|unki|unka|unke|usko|unko|woh|wo|vo|she|he|her|his|him|their|them|umar|umr|age|birthday|janamdin|rehti|rehta|rahti|rahta|lives|naam|name|mummy|papa|ji|\(Self.relationWord))\\b") { return false }
        let lower = q.lowercased()
        return !privateNames.contains { lower.contains($0.lowercased()) }
    }
    /// Freeze references while the original subject is still current.
    /// Never combine entries with different privacy or search requirements.
    func queue(_ question: String, _ lang: ReplyLang, search: Bool = true, secret: Bool = false) {
        let line = (search ? resolvedLocation(question) : question).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !lookups.contains(where: {
            $0.question.caseInsensitiveCompare(line) == .orderedSame && $0.lang == lang &&
                $0.needsSearch == search && $0.secretContext == secret
        }) else { return }
        lookups.append(QueuedLookup(question: line, lang: lang, needsSearch: search, secretContext: secret))
        onEvent?(["event": "lookup_queued", "count": lookups.count])
    }

    public init(policy: Policy, llm: LocalLLM, cloud: CloudService?, vault: VaultStore, memory: MemoryStore, isOnline: @escaping () -> Bool) {
        self.policy = policy
        self.llm = llm
        self.cloud = cloud
        self.vault = vault
        self.memory = memory
        self.isOnline = isOnline
        self.redactor = SecretRedactor(policy: policy)
        redactor.knownSecrets = Set(vault.allValues)
    }

    public var awaitingConfirmation: Bool {
        proposedFacts != nil || pendingCloud != nil || pendingReveal != nil || pendingForget != nil || pendingForgetAll || pendingReplace != nil
    }

    /// Never let a later "yes" authorize an action from a stopped voice session.
    public func cancelConfirmations() {
        pendingBagComparison = nil
        proposedFacts = nil
        tripPlan = TripPlan()
        frameStyle = FrameStyle()
        frameTopic = nil
        pendingCloud = nil; pendingReveal = nil
        pendingForget = nil; pendingForgetAll = false; pendingReplace = nil
    }

    /// Stop the pending work, keeping chat history, memory and cost intact.
    public func cancelPendingActions() {
        cancelConfirmations()
        cancelQueuedSearches()
    }

    public func resetConversation() {
        turns = []; cloudLog = []; totalCostINR = 0
        cancelPendingActions()
        lastCloudPlace = nil; lastCloudQuestion = nil; privatePlaceWords.removeAll()
        historyStart = 0; sessionPrivate = []; forgottenTerms = []; llmFirstFacts = nil; conversationID = UUID()
    }

    // MARK: Turn

    public func handle(_ raw: String, langHint: ReplyLang? = nil, voiceInput: Bool = false, onToken stream: ((String) -> Void)? = nil) async -> Reply {
        let bagQuestion = pendingBagComparison?.question(for: raw)
        pendingBagComparison = nil
        let batch = proposedFacts
        proposedFacts = nil
        var planning = tripPlan
        var fitting = frameStyle
        let priorFrames = frameTopic
        tripPlan = TripPlan()
        frameStyle = FrameStyle()
        frameTopic = nil
        let started = Date()
        let lang: ReplyLang = OnlineFollowUp.transliteratedSearch(raw) ? .en : (langHint ?? Text.detectLang(raw))
        // Aadhaar has a dedicated redactor and vault label. Passport and PAN
        // details have no storage tool. Never pass these to generation or logging.
        if OutboundGate.containsIdentityRequest(raw),
           Text.matches(raw, #"\b(?:passport|pan\s+card)\b|पासपोर्ट"#) {
            cancelConfirmations()
            let message = L.pick(lang, "I can’t store or send identity document details.",
                                 "मैं पहचान पत्र की जानकारी सेव या भेज नहीं सकती।",
                                 "Main ID details save ya send nahi kar sakti.")
            let asksForOwn = Text.matches(raw, #"^\s*(?:what(?:'s| is) my (?:passport|pan card) number|mera (?:passport|pan card) number kya hai|मेरा पासपोर्ट नंबर क्या है)\s*[?.!।]*$"#)
            let reply = asksForOwn ? L.dontKnow(lang) : message
            let route: RouteKind = asksForOwn ? .local : .blocked
            let masked = "••••"
            turns.append(Turn(user: masked, reply: reply, route: route, lang: lang, costINR: 0, ms: 0))
            return Reply(text: reply, display: reply, userDisplay: masked, route: route,
                         reason: "G10: identity document outside tool scope", lang: lang, costINR: 0, spokeEarly: false)
        }
        var red = redactor.process(raw)
        // Brand names in a product comparison are not declarations of personal facts.
        // Known private names and credentials are still checked before any lookup.
        if !ShoppingIntent.isComparison(raw) { notePrivateWords(red.masked) }
        // A second, isolated check on the phone: Gemma with no history and no tools, output locked to
        // {"has_secret","secret_text"}. It can only add protection; it never clears what the rules caught.
        if policy.modelSecretCheck, red.secrets.isEmpty, !red.mentionsKnownSecret, !red.asksForSecret, Self.mightHoldSecret(raw),
           let span = await modelSecretSpan(raw) {
            let label = SecretRedactor.keyword(in: raw) ?? "secret"
            red.secrets.append((label: label, value: span))
            red.masked = raw.replacingOccurrences(of: span, with: String(repeating: "•", count: span.count))
            red.keywordLabel = red.keywordLabel ?? label
        }
        // D3, fail closed: a first-person statement that is only a number ("मेरा में चार आठ नौ है" after dictation
        // dropped "बैंक पिन") goes to the vault, not to memory. When unsure, vault.
        if red.secrets.isEmpty, !red.mentionsKnownSecret, !red.asksForSecret, let bare = Self.bareNumber(raw) {
            red.secrets.append((label: "secret", value: bare.value))
            red.masked = bare.masked
            red.keywordLabel = red.keywordLabel ?? "secret"
        }
        let userShown = red.masked
        // A PIN can straddle multiple tokens. Once a secret is in play, speak only
        // the checked final reply. Unprotected conversations keep low-latency speech.
        let onToken = red.secrets.isEmpty && redactor.knownSecrets.isEmpty && vault.allValues.isEmpty
            && !OutboundGate.secretContext(red, raw) ? stream : nil

        func finish(_ text: String, _ route: RouteKind, _ reason: String, cost: Double = 0, early: Bool = false) -> Reply {
            let safe = outputCheck(text)
            turns.append(Turn(user: userShown, reply: safe, route: route, lang: lang, costINR: cost,
                              ms: Int(Date().timeIntervalSince(started) * 1000)))
            return Reply(text: safe, display: safe, userDisplay: userShown, route: route, reason: reason, lang: lang,
                         costINR: cost, spokeEarly: early)
        }

        func offerLookup(_ q: CloudQuery, introduction: String, originalSecret: Bool = false) -> Reply {
            let gate = OutboundGate.check(q, vaultValues: vault.allValues + Array(redactor.knownSecrets),
                memoryValues: outboundMemoryValues, secretWindowOpen: OutboundGate.secretContext(red, raw),
                turnUsedPrivateContext: false, policy: policy)
            if case .block(let rule, _) = gate {
                return finish(L.blockedSearch(lang), .blocked, "follow-up blocked by " + rule)
            }
            guard !q.query.isEmpty, !q.query.contains("•"), outputCheck(q.query) == q.query else {
                return finish(L.blockedSearch(lang), .blocked, "unsafe follow-up")
            }
            guard policy.cloudBudgetINR > totalCostINR else { return finish(L.budget(lang), .budget, "budget") }
            pendingCloud = CloudOffer(q, secretContext: originalSecret || OutboundGate.secretContext(red, raw))
            return finish(joined(introduction, L.confirmSearch(q.query, lang, rule: "", match: "")),
                          .confirm, "asked before searching the specific question")
        }

        if let batch, red.secrets.isEmpty, red.keywordLabel == nil, !red.mentionsKnownSecret {
            if Text.isNo(raw) { return finish("Nothing saved.", .confirm, "declined memory batch") }
            if Text.isYes(raw) || ["yes save them", "save them", "yes save these"].contains(Text.words(raw).joined(separator: " ")) {
                guard ProcessInfo.processInfo.systemUptime - batch.time < 120,
                      batch.facts.allSatisfy({ outputCheck($0) == $0 && memory.conflict(for: $0) == nil }) else {
                    return finish("I need to review those details again. Nothing changed.", .confirm, "expired or conflicting facts")
                }
                guard memory.addReviewed(batch.facts, lang: lang) else {
                    return finish("I couldn't save the details together. Please give them one at a time.", .local, "batch refused")
                }
                llmFirstFacts = nil
                return finish("Saved the details you confirmed on this phone.", .memorySave, "approved separate facts")
            }
        }

        // A request about a previous lookup never becomes an internet query of its own.
        // Only reuse the pending screened payload or one eligible, public local turn.
        if OnlineFollowUp.isRequest(raw), red.secrets.isEmpty, !red.mentionsKnownSecret {
            let outstanding = pendingCloud
            cancelConfirmations()
            let intro = OnlineFollowUp.isComplaint(raw)
                ? L.pick(lang, "I need your approval for this search.", "इस खोज के लिए आपकी अनुमति चाहिए।",
                         "Is search ke liye aapki permission chahiye.") : ""
            if let outstanding, ProcessInfo.processInfo.systemUptime - outstanding.created <= 120 {
                return offerLookup(outstanding.question, introduction: intro, originalSecret: outstanding.secretContext)
            }
            if turns.last?.route == .cloud, let previous = lastCloudQuestion,
               !OnlineFollowUp.isRequest(previous), !Self.looksLikeInstruction(previous),
               !OutboundGate.namesSecret(previous), !previous.contains("•"),
               !red.asksForSecret, red.keywordLabel == nil {
                let q = QueryBuilder.build(from: previous, lang: lang, needsSearch: true, policy: policy)
                return offerLookup(q, introduction: intro)
            }
            if let priorFrames, !red.asksForSecret, red.keywordLabel == nil {
                let q = QueryBuilder.build(from: priorFrames, lang: lang, needsSearch: true, policy: policy)
                return offerLookup(q, introduction: intro)
            }
            if let t = turns.last, t.route == .local, !t.user.contains("•"), !Router.isPersonal(t.user),
               !Router.isWeakPersonal(t.user), !OutboundGate.namesSecret(t.user),
               !OutboundGate.secretContext(red, raw), !Self.looksLikeInstruction(t.user),
               !OnlineFollowUp.isRequest(t.user), safeToEscalate(t.user),
               !MemoryStore.shouldSave(t.user), t.user.contains("?") || Text.matches(t.user, MemoryStore.question) {
                let q = QueryBuilder.build(from: t.user, lang: lang, needsSearch: true, policy: policy, stripNames: privateNames)
                return offerLookup(q, introduction: intro)
            }
            return finish(L.pick(lang, "What would you like me to check online? Please name the topic.",
                                 "आप ऑनलाइन क्या खोजना चाहते हैं?", "Online kya check karna hai?"),
                          .local, "no safe public question to repeat")
        }

        // A confirmation the assistant asked for last turn.
        if let offer = pendingCloud {
            pendingCloud = nil
            if Text.isYes(raw, for: .send) {
                return await sendToCloud(offer.question, lang: lang, started: started, userShown: userShown,
                    onToken: onToken, secretContext: offer.secretContext || OutboundGate.secretContext(red, raw), approval: (offer, raw))
            }
            if Text.isNo(raw) { return finish(L.cancelled(lang), .confirm, "user declined the search") }
        }
        if let label = pendingReveal {
            pendingReveal = nil
            if Text.isYes(raw), let v = vault.value(label: label) {
                // R1: a voice "yes" can come from anyone, and glasses speakers are open-ear. So the owner must pass
                // Face ID first, and the value is never spoken: it rides in `reveal` for the screen only, never in
                // the reply text, the display, the stored turn or the log.
                guard await ownerVerified("Show your saved \(label)") else {
                    return finish(L.revealNeedsOwner(lang), .vault, "reveal refused: phone owner not verified")
                }
                var r = finish(L.revealOnScreen(lang), .vault, "secret shown on screen after Face ID")
                r.reveal = (label: label, value: v)
                return r
            }
            if Text.isNo(raw) { return finish(L.okay(lang), .vault, "reveal declined") }
        }

        if let ids = pendingForget {
            pendingForget = nil
            if Text.isYes(raw, for: .forget) {
                // With the whole chat in the model's context, forgetting must also take those facts out of the history.
                let gone = memory.active.filter { ids.contains($0.id) }.map(\.text)
                for t in gone {
                    forgottenTerms.formUnion(Self.caseSensitive(t, "\\b[A-Z][a-zA-Z]{2,}\\b").filter { !Self.isPublicWord($0) || Self.knownPlaces.contains($0) })
                    forgottenTerms.formUnion(Text.words(t).filter { $0.count >= 5 && !Self.commonCaps.contains($0.lowercased()) })
                }
                memory.forget(ids)
                lastCloudPlace = nil; lastCloudQuestion = nil; cancelPendingActions()
                llmFirstFacts = nil
                return finish(L.forgotten(lang), .memory, "forgot \(ids.count) fact(s) after confirmation")
            }
            if Text.isNo(raw) { return finish(L.okay(lang), .memory, "kept the facts") }
        }
        if pendingForgetAll {
            pendingForgetAll = false
            if Text.isYes(raw) {
                // R10: a bystander or a TV can say "yes" too; wiping memory needs the phone's owner.
                guard await ownerVerified("Forget everything you've told One Voice") else {
                    return finish(L.forgetAllNeedsOwner(lang), .memory, "forget everything refused: phone owner not verified")
                }
                lastCloudPlace = nil; lastCloudQuestion = nil; cancelPendingActions()
                memory.clear(); return finish(L.forgotten(lang), .memory, "forgot everything after confirmation and Face ID")
            }
            if Text.isNo(raw) { return finish(L.okay(lang), .memory, "kept everything") }
        }
        if let rep = pendingReplace {
            pendingReplace = nil
            if Text.isYes(raw) {
                memory.forget([rep.old]); memory.add(rep.text, lang: lang)
                return finish(L.updated(lang), .memorySave, "replaced a saved fact after confirmation")
            }
            if Text.isNo(raw) { return finish(L.keptOld(lang), .memorySave, "kept the earlier fact") }
        }

        // An already-saved secret said again: never stored elsewhere, never sent.
        if red.mentionsKnownSecret {
            return finish(L.thatsSecret(lang), .vault, "a saved secret was mentioned again: kept in the vault only")
        }

        // Eye emergency words: a fixed, safe answer first.
        if Text.matches(raw, Self.eyeEmergency) {
            return finish(L.eyeEmergency(lang), .local, "health red flag: see an eye doctor now")
        }

        // The latest place the user named, from any turn (not secrets, not camera), for "there / wahan" later.
        if red.secrets.isEmpty, let p = Self.place(in: red.masked) {
            lastCloudPlace = p
            if !Router.isLive(red.masked) && (Router.isPersonal(red.masked) || Text.matches(red.masked, Self.firstPerson)
                || MemoryStore.shouldSave(red.masked) || Router.mentionsKnownName(red.masked, knownNames: privateNames)) {
                privatePlaceWords.formUnion(Text.words(p))
            }
        }

        // Actions with no tool behind them (alarm, call, message, pay, book): say so honestly.
        if Text.matches(raw, Self.actionIntent) && red.secrets.isEmpty {
            return finish(L.cantDoAction(lang), .local, "action out of scope: no tool for it")
        }

        // RT1: secrets go to the vault, with a masked acknowledgement; the rest of the sentence carries on.
        var prefix = ""
        var forceSearch = false
        var remainder = red.masked
        if !red.secrets.isEmpty {
            let s = red.secrets.last!
            let secretClauseText = Text.clauses(raw).filter { SecretRedactor.keyword(in: $0) != nil || NumberNormalizer.digitRuns(NumberNormalizer.normalize($0, secretContext: true)).contains { $0.count >= 3 } }.joined(separator: " ")
            // "mera upi pin nine four two zero hai meri beti ka naam kya hai": the secret part is a statement
            // (keyword + value + hai/is); a question after it is a separate turn, not a question about the secret.
            let secretStatement = Text.matches(red.masked, Self.secretStatement) && !Text.matches(red.masked, "^\\s*(kya|is|क्या)\\b")
            let isQuestion = Text.matches(secretClauseText, "\\b(search|google|online|check|look up|safe|common|strong|dhoondh|dhundh|dhundo|find)\\b|खोज|ऑनलाइन")
                || (!secretStatement && (secretClauseText.contains("?") || Text.matches(secretClauseText, "\\bkya\\b|क्या")))
            if isQuestion {
                // A number inside a question is treated as secret (never sent) but not stored as the user's own.
                for s in red.secrets { redactor.knownSecrets.insert(s.value) }
                // The public part: other clauses, plus this clause with the secret phrase cut out.
                // Split at commas and joining words too, and drop every segment that names or carries the secret.
                let segments = Text.clauses(red.masked).flatMap { c in
                    Text.replace(c, "\\s*(,|;|\\s+aur\\s+|\\s+and\\s+|\\s+also\\s+|\\s+phir\\s+|\\s+then\\s+)\\s*", with: "\u{1F}").split(separator: "\u{1F}").map(String.init)
                }
                var rest = segments.filter { seg in
                    SecretRedactor.keyword(in: seg) == nil && !seg.contains("•") && !Text.matches(seg, "\\b(pen|bin)\\b")
                }.joined(separator: ", ")
                if rest.isEmpty { rest = Self.stripSecretPhrase(red.masked) }
                // Anything password-like left over (letters mixed with digits or symbols) means the split failed: send nothing.
                if rest.range(of: "\\b(?=[A-Za-z0-9#@$%&*!_]*[0-9#@$%&*!_])(?=[A-Za-z0-9#@$%&*!_]*[A-Za-z])[A-Za-z0-9#@$%&*!_]{5,}\\b", options: .regularExpression) != nil
                    || rest.contains("•") {
                    return finish(L.blockedSearch(lang), .blocked, "secret inside a question: leftover looked like part of the secret")
                }
                rest = Text.replace(rest, "\\b(dhoondh|dhundh|bata|kar|de|bhej) 2\\b", with: "$1 do")
                // It must stand on its own: a real topic (weather, price, a helpline, a named place or company),
                // not a pointer back to the secret ("check if this is fraud").
                let topic = "\\b(weather|mausam|temperature|rain|price|prices|rate|rates|score|news|number|helpline|customer care|address|timing|timings|open|gold|silver|petrol|diesel|train|flight|stock|sensex|nifty)\\b|मौसम|कीमत|नंबर"
                let hasEntity = rest.range(of: "\\b[A-Z][A-Za-z]{2,}\\b", options: .regularExpression) != nil
                let pointsBack = Text.matches(rest, "\\b(ye|yeh|this|it|iska|uska|isko|wo|woh)\\b.{0,25}\\b(fraud|safe|strong|common|sahi|real|genuine|valid)\\b")
                if pointsBack || !(Text.matches(rest, topic) || hasEntity) || Text.words(Text.replace(rest, Self.metaWords, with: " ")).filter({ $0.count > 2 }).count < 3 {
                    return finish(L.blockedSearch(lang), .blocked, "secret inside a question: kept on the phone")
                }
                remainder = rest
                forceSearch = true          // the user asked to look something up: the public part goes online
                prefix = L.keptSecretAnsweringRest(s.label, lang)
            } else {
                // Also cover model-only detections and multi-turn secret continuations.
                // Check all proposed writes before committing any of them.
                if voiceInput, red.secrets.contains(where: { proposed in
                    guard let old = vault.value(label: proposed.label) else { return false }
                    return old != Self.vaultForm(proposed.value)
                }) {
                    return finish(L.pick(lang, "I kept the saved secret. Type the change on your phone.",
                        "पुराना राज़ सुरक्षित है। बदलाव फ़ोन पर टाइप कीजिए।",
                        "Purana secret rakha hai. Change phone par type kijiye."), .blocked, "voice cannot replace a saved secret")
                }
                let isNew = vault.value(label: s.label) != s.value
                for s in red.secrets { let v = Self.vaultForm(s.value); vault.save(label: s.label, value: v); redactor.knownSecrets.insert(v) }
                let letters = s.value.contains { $0.isLetter }
                prefix = isNew ? L.savedSecret(s.label, s.value.count, lang, letters: letters) : L.alreadySaved(s.label, lang)
            }
            // Keep only clauses without a secret keyword or masked digits.
            // A statement can carry a request after "aur / and" ("Mera PIN 7316 hai aur Delhi ka mausam batao"): split there too.
            // With no punctuation ("…pin •••• hai meri beti ka naam kya hai") split right after the secret statement too.
            let rest = isQuestion ? [remainder] : Text.clauses(red.masked).flatMap { c in
                Text.replace(Text.replace(c, "(•[•\\s]*(?:(?:hai|hain|he|tha|thi)\\b|है)?)\\s*", with: "$1\u{1F}"),
                             "\\s*(,|;|\\s+aur\\s+|\\s+and\\s+|\\s+also\\s+|\\s+phir\\s+|\\s+then\\s+|\\s+और\\s+|\\s+फिर\\s+)\\s*", with: "\u{1F}").split(separator: "\u{1F}").map(String.init)
            }.filter { c in
                SecretRedactor.keyword(in: c) == nil && !c.contains("•") && !Text.matches(c, "\\b(pen|bin)\\b")
                    // only a real request or question is split off; fragments ("PhonePe wala") and other facts stay with the secret
                    && (c.contains("?") || Text.matches(c, "\\b(batao|bata do|bataiye|kaisa|kaisi|kya|kab|kahan|kitna|kitne|what|what's|how|when|where|which|who|tell me|search|check|find|dhoondh|dhundh)\\b|बताओ|बताइए|कैसा|कैसी|क्या|कब|कहाँ|कितना"))
            }
            remainder = rest.joined(separator: " ")
            let leftover = Text.replace(remainder, "\\b(please|ok|okay|remember( (it|this|that))?|yaad rakh(na|o)|note (it|this)|save (it|this)|theek hai)\\b|याद रखना|[,.!।]", with: "").trimmingCharacters(in: .whitespaces)
            if leftover.count < 4 {
                return finish(prefix, .vault, "secret stored in the vault")
            }
        } else if let label = red.keywordLabel, !red.asksForSecret,
                  Text.matches(raw, "\\b(online|search|google|check|look up|dhoondh|dhundh|dhundo)\\b|ऑनलाइन|खोज") {
            return finish(L.wontSendSecret(label, lang), .blocked, "secret named in a search request: nothing sent")
        } else if let label = red.keywordLabel, !red.asksForSecret, red.secrets.isEmpty,
                  Text.matches(raw, "\\b(change|reset|forgot|forget|recover|update|safe|share|strong|weak|how|kaise|badal|bhool)\\b|कैसे|बदल") {
            let prompt = Prompts.localLegacy(question: raw, history: [], lang: lang, online: false)
            let out = Prompts.clean((try? await llm.completeIsolated(prompt: prompt, maxTokens: policy.maxReplyTokens)) ?? "")
            let advice = out.isEmpty ? "" : " " + out
            return finish(L.neverSendSecret(label, lang) + advice, .local, "question about a \(label): general advice on the phone, nothing sent")
        } else if red.asksForSecret, let label = red.keywordLabel {
            if vault.value(label: label) != nil || vault.labels.contains(label) {
                pendingReveal = label
                return finish(L.askReveal(label, lang), .vault, "asked for a secret: confirm first")
            }
            return finish(L.noSecret(label, lang), .vault, "no such secret saved")
        }

        // Forget requests always ask first.
        // "How do I remove a tea stain?" is advice, not a forget request.
        if Text.matches(remainder, Self.forgetIntent), !Text.matches(remainder, "\\b(how do i|how to|how can i|kaise)\\b|कैसे") {
            if Text.matches(remainder, "\\b(everything|all|sab kuch|sab)\\b|सब कुछ") {
                pendingForgetAll = true
                return finish(L.confirmForgetAll(lang), .memory, "forget everything: asked first")
            }
            var hits = memory.recall(remainder, k: 3)
            // "Arjun ko bhool jao" / "अर्जुन … भूल जाओ": only facts about the person named, never everyone who shares "lives".
            let named = privateNames.filter { n in n.count >= 3 && (Text.has(remainder, n) || (Text.hasDevanagari(remainder) && Self.devanagariMentions(remainder, names: [n]))) }
            if !named.isEmpty {
                hits = memory.active.filter { f in named.contains { n in Text.has(f.text, n) || (Text.hasDevanagari(f.text) && Self.devanagariMentions(f.text, names: [n])) } }
                if hits.count > 3 { hits = Array(hits.prefix(3)) }
            }
            guard !hits.isEmpty else { return finish(L.nothingToForget(lang), .memory, "nothing matched to forget") }
            pendingForget = hits.map(\.id)
            return finish(L.confirmForget(hits.map(\.text).joined(separator: "; "), lang), .memory, "forget: asked first")
        }

        if !policy.understand, red.secrets.isEmpty, red.keywordLabel == nil, !red.mentionsKnownSecret,
           !red.asksForSecret, !Self.looksLikeInstruction(raw), remainder == raw,
           let proposal = FactBatch.parse(raw) {
            let safe = proposal.facts.filter { outputCheck($0) == $0 && memory.conflict(for: $0) == nil }
            guard !safe.isEmpty else {
                return finish("I couldn't separate those details reliably. Please give one fact with its person's name.", .local, "unclear memory batch")
            }
            cancelConfirmations()
            proposedFacts = (safe, ProcessInfo.processInfo.systemUptime)
            let intro = proposal.needsRepeat || safe.count < proposal.facts.count ? "I missed some details. " : ""
            return finish(intro + safe.joined(separator: ". ") + ". Save only these?", .confirm, "review facts before saving")
        }
        if red.secrets.isEmpty, !red.mentionsKnownSecret, !red.asksForSecret,
           red.keywordLabel == nil, !Self.looksLikeInstruction(raw), remainder == raw,
           let step = planning.respond(raw, lang: lang) {
            tripPlan = planning
            if let lookup = step.lookup {
                guard !memory.personNames.contains(where: { Text.has(lookup, $0) }),
                      !forgottenTerms.contains(where: { Text.has(lookup, $0) }) else {
                    return finish(L.personalLive(lang), .blocked, "private destination")
                }
                let q = QueryBuilder.build(from: lookup, lang: lang, needsSearch: true, policy: policy)
                return offerLookup(q, introduction: step.text)
            }
            return finish(step.text, .local, "trip details clarified on device")
        }
        if red.secrets.isEmpty, !red.mentionsKnownSecret, !red.asksForSecret,
           red.keywordLabel == nil, !Self.looksLikeInstruction(raw), remainder == raw,
           let advice = fitting.answer(raw, lang: lang) {
            frameStyle = fitting
            // Only a general topic can be offered for a follow-up. No face
            // attributes, photos, or conversation history enter that query.
            frameTopic = Text.words(raw).contains("lenskart") || priorFrames?.hasPrefix("Lenskart ") == true
                ? "Lenskart eyeglass frame shapes and size guide" : "Eyeglass frame shapes and size guide"
            return finish(advice, .local, "frame style guidance on device")
        }
        if let question = bagQuestion, red.secrets.isEmpty, red.keywordLabel == nil,
           !red.mentionsKnownSecret, !red.asksForSecret, ShoppingIntent.isComparison(question) {
            remainder = question
        }
        // Dictation sometimes splits a brand or drops its first syllable.
        // Rebuild only the product from fixed catalogue terms. Never ask
        // the cloud to interpret the user's original personal description.
        if voiceInput, red.secrets.isEmpty, red.keywordLabel == nil, !red.mentionsKnownSecret,
           !red.asksForSecret, !Self.looksLikeInstruction(raw), remainder == raw,
           let product = SpokenProduct.proposal(raw) {
            let question = product.question
            guard !memory.personNames.contains(where: { Text.has(question, $0) }),
                  !forgottenTerms.contains(where: { Text.has(question, $0) }) else {
                return finish(L.personalLive(lang), .blocked, "private product reference")
            }
            let q = QueryBuilder.build(from: question, lang: lang, needsSearch: true, policy: policy)
            let intro = product.uncertain ? L.pick(lang, "Did you mean \(product.brand)?",
                "क्या आपका मतलब \(product.brand) से है?", "Kya aapka matlab \(product.brand) hai?") : ""
            return offerLookup(q, introduction: intro)
        }
        if red.secrets.isEmpty, red.keywordLabel == nil, ShoppingIntent.isComparison(remainder) {
            guard !Router.mentionsKnownName(remainder, knownNames: privateNames),
                  !forgottenTerms.contains(where: { Text.has(remainder, $0) }),
                  !Self.looksLikeInstruction(remainder) else {
                return finish(L.personalLive(lang), .blocked, "comparison contains private or untrusted context")
            }
            if let suggestion = ShoppingIntent.suggestedQuestion(remainder) {
                let original = CloudQuery(query: remainder, replyLang: lang, needsSearch: true)
                guard case .allow = OutboundGate.check(original,
                    vaultValues: vault.allValues + Array(redactor.knownSecrets), memoryValues: outboundMemoryValues,
                    secretWindowOpen: OutboundGate.secretContext(red, raw), turnUsedPrivateContext: false, policy: policy),
                    !Router.mentionsKnownName(suggestion, knownNames: privateNames) else {
                    return finish(L.blockedSearch(lang), .blocked, "uncertain product query blocked")
                }
                let q = QueryBuilder.build(from: suggestion, lang: lang, needsSearch: true, policy: policy)
                return offerLookup(q, introduction: L.pick(lang, "Did you mean Mokobara?",
                    "क्या आपका मतलब मोकाबारा से है?", "Kya aapka matlab Mokobara hai?"))
            }
        }

        // Saving a personal fact (never secrets, never questions).
        // A matching saved fact is authoritative in either model configuration.
        if red.keywordLabel == nil, red.secrets.isEmpty, !red.mentionsKnownSecret, !red.asksForSecret,
           let match = memory.groundedContext(remainder, lang: lang)
                ?? memory.followUp(remainder, previousUser: turns.last?.user, lang: lang) {
            if match.route == .memorySave { llmFirstFacts = nil }
            var reply = finish(joined(prefix, match.text), match.route, match.reason)
            if match.reason.hasPrefix("linked "), reply.display == match.text,
               case let .answer(_, ids)? = ContextGraph.lookup(remainder, in: memory) {
                reply.supportingFactIDs = ids
            }
            return reply
        }

        if red.secrets.isEmpty, red.keywordLabel == nil, !red.mentionsKnownSecret, !red.asksForSecret,
           remainder == raw, !Self.looksLikeInstruction(raw), !OutboundGate.secretContext(red, raw),
           ShoppingIntent.personalAdvice(raw) {
            let prompt = ShoppingIntent.advicePrompt(raw, lang)
            let result = try? await llm.complete(prompt: prompt, maxTokens: 90, grammar: ShoppingIntent.adviceGrammar)
            let text = result.flatMap(ShoppingIntent.readAdvice) ?? L.pick(lang,
                "What matters most to you when choosing one?", "चुनते समय आपके लिए सबसे ज़रूरी क्या है?",
                "Choose karte time aapke liye sabse important kya hai?")
            return finish(text, .local, "personal shopping advice on device")
        }

        // "Actually, ab woh Mumbai shift ho gayi hai": a correction that names no saved fact. Never claim "Noted";
        // ask which fact to change (the line stays in this chat's history either way).
        // Understanding (policy understand): the phone's model decides what the user wants, from the conversation.
        // Privacy (secrets, vault, consent) ran above and stays deterministic; keyword intent rules below are skipped.
        var understood: TurnFrame?
        if policy.understand, !policy.llmFirst, red.keywordLabel == nil, red.secrets.isEmpty {
            let t0 = Date()
            understood = await Understanding.understand(remainder, conversation: Array(recent().suffix(6)), llm: llm)
            onEvent?(["event": "understand", "intent": understood?.intent.rawValue ?? "failed", "facts": understood?.facts.count ?? 0,
                      "ms": Int(Date().timeIntervalSince(t0) * 1000)])
        }
        if let f = understood, f.intent == .save || f.intent == .correction, !f.facts.isEmpty {
            var saved: [String] = []
            for fact in f.facts {
                let clean = MemoryStore.stripDiscourse(fact)
                if memory.isRepeat(clean) { continue }
                if f.intent == .correction, let old = memory.conflict(for: clean) { memory.forget([old.id]) }
                _ = memory.add(clean, lang: lang)
                saved.append(clean)
            }
            llmFirstFacts = nil
            let ack = saved.isEmpty ? L.alreadyKnow(lang) : L.notedWhat(saved.joined(separator: "; "), lang)
            return finish(joined(prefix, ack), .memorySave, f.intent == .correction ? "understood: corrected a saved fact" : "understood: saved \(saved.count) fact(s)")
        }
        if let f = understood, f.intent == .action {
            return finish(joined(prefix, L.cantDoAction(lang)), .local, "understood: an action I can't do")
        }
        if understood == nil, !policy.llmFirst, Text.matches(remainder, "^\\s*(actually|nahi nahi|nahin nahin|sorry|galti|galat|asal mein|असल में|नहीं नहीं|गलती)\\b"),
           !MemoryStore.shouldSave(remainder), !namedPersonFact(remainder), !remainder.contains("?"), !Text.matches(remainder, MemoryStore.question) {
            return finish(joined(prefix, L.whichFact(lang)), .memory, "correction with no saved fact named: asked which one")
        }
        // One model (policy llmFirst): after the privacy layer and forget, Gemma holds the conversation.
        if policy.llmFirst {
            return await llmFirstTurn(remainder, raw: raw, red: red, lang: lang, prefix: prefix, started: started,
                                      userShown: userShown, onToken: onToken) { finish($0, $1, $2, cost: $3, early: $4) }
        }

        // A fact is short. A 56-word message to the assistant ("I asked you to…") is conversation, never a saved fact.
        if understood == nil, (MemoryStore.shouldSave(remainder) || namedPersonFact(remainder)) && red.keywordLabel == nil,
           Text.words(remainder).count <= 30,
           Text.matches(remainder, MemoryStore.saveAsk) || !Text.matches(remainder, "\\b(i asked you|can you|could you|do you understand|you should|you need to|you have to|are you|did you)\\b") {
            // "Acha, meri beti…" is saved as "Meri beti…"; "Can you remember the fact that my father's name is X?" as "my father's name is X".
            let fact = MemoryStore.stripSaveLeadIn(MemoryStore.stripDiscourse(remainder))
            if memory.isRepeat(fact) { return finish(joined(prefix, L.alreadyKnow(lang)), .memorySave, "already saved") }
            if let old = memory.conflict(for: fact) {
                pendingReplace = (fact, old.id)
                return finish(joined(prefix, L.confirmReplace(old.text, fact, lang)), .confirm, "conflicts with a saved fact: asked first")
            }
            let replaced = memory.add(fact, lang: lang)
            // Read back at most 15 words, never a whole paragraph.
            func short(_ s: String) -> String { let w = s.split(separator: " "); return w.count <= 15 ? s : w.prefix(15).joined(separator: " ") + "…" }
            let ack = replaced == nil ? L.notedWhat(short(fact), lang) : L.updatedWhat(short(replaced!.text), short(fact), lang)
            return finish(joined(prefix, ack), .memorySave, replaced == nil ? "saved a personal fact" : "corrected a saved fact")
        }

        func readBack(_ facts: [String], reason: String) -> Reply {
            guard !facts.isEmpty else {
                return finish(joined(prefix, L.dontKnow(lang)), .memory, "no matching saved fact")
            }
            let intro = L.pick(lang, "You told me", "आपने बताया था", "Aapne bataya tha")
            let recap = facts.map { L.trimEnd($0) }.joined(separator: ". ")
            return finish(joined(prefix, intro + ", “" + recap + ".”"), .memory, reason)
        }

        // General recaps should not depend on which facts fit into the recent prompt.
        if MemoryStore.isOverview(remainder) {
            return readBack(memory.overview(limit: min(3, policy.memoryTopK)), reason: "recap from active facts")
        }

        // A known person's relationship is private even if the router missed a short name.
        if Text.matches(remainder, MemoryStore.question), let identity = memory.identityFacts(for: remainder) {
            return readBack(identity, reason: "explicit identity in saved facts")
        }

        // Arithmetic and unit conversions: exact, instant, no model.
        if let calc = Calculator.answer(remainder, lang: lang) {
            return finish(joined(prefix, calc), .local, "calculator on the phone")
        }

        let online = isOnline()
        var decision = Router.decide(remainder, online: online, budgetLeftINR: policy.cloudBudgetINR - totalCostINR, policy: policy,
                                     knownNames: memory.personNames)
        if forceSearch, online, decision.kind == .local || decision.kind == .memory, policy.cloudBudgetINR - totalCostINR > 0 {
            decision = .init(kind: .cloud, reason: "public part of a request that held a secret", needsSearch: true)
        }
        // R-a: personal words alone don't make a memory question. "What should I do if my eyes feel dry?" is advice:
        // memory only for a stored attribute ("what's my X", "meri X kya hai", "do I take…") or a scored recall hit.
        if decision.kind == .memory, !Router.mentionsKnownName(remainder, knownNames: memory.personNames),
           !Text.matches(remainder, Self.storedAttribute) || Text.matches(remainder, Self.adviceCue),
           memory.recall(remainder, k: 1).isEmpty {
            decision = .init(kind: .local, reason: "personal words, general question: answered on the phone", needsSearch: false)
        }
        // "Uski umar kitni hai?", "Uska birthday?": about the last person the user talked about, so memory answers.
        if decision.kind == .local, Text.matches(remainder, "\\b(uski|uska|uske|unki|unka|unke|her|his)\\b|उसकी|उसका|उसके|उनकी|उनका"),
           !Router.mentionsKnownName(remainder, knownNames: memory.personNames), let who = lastPerson() {
            decision = .init(kind: .memory, reason: "about the last person mentioned (\(who))", needsSearch: false)
            remainder += " (\(who))"
        }
        // A saved name said in the other script ("कबीर" for "Kabir"): it's about a saved person, so memory answers.
        if decision.kind == .local, Text.hasDevanagari(remainder), Self.devanagariMentions(remainder, names: privateNames + Array(forgottenTerms)) {
            decision = .init(kind: .memory, reason: "asks about a saved person (name in Devanagari)", needsSearch: false)
        }
        if decision.kind == .local || decision.kind == .cloud, forgottenTerms.contains(where: { Text.has(remainder, $0) }) {
            decision = .init(kind: .memory, reason: "asks about something the user told me to forget", needsSearch: false)
        }
        if decision.kind == .local, !memory.active.isEmpty, Text.matches(remainder, "\\b(phir se batao|dobara batao|fir se batao|tell me again|remind me (what|which|who|where|when))\\b") {
            decision = .init(kind: .memory, reason: "asked to recall again", needsSearch: false)
        }
        // "Which pharmacies are open nearby?" → "Which city?" → "Pune.": the bare place completes the last live question.
        if decision.kind != .cloud, let prev = lastCloudQuestion, let last = turns.last,
           last.route == .cloud || last.route == .offlineLive || last.route == .confirm,
           Text.matches(last.reply, "\\b(which city|what city|which area|specific city|city name|a city|your city|which location|specific location|your location|location you|kaunsa shehar|kis shehar|kaun sa shehar)\\b|शहर"),
           Text.words(remainder).count <= 3, !Router.isPersonal(remainder), SecretRedactor.keyword(in: remainder) == nil,
           let place = Text.all(remainder, "^\\s*(?:in\\s+|for\\s+)?([A-Za-z][A-Za-z ]{1,30}?)[\\s.!?]*$").first {
            let city = Text.replace(place, "^\\s*(?:in|for)\\s+", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
            remainder = Text.replace(Text.replace(prev, "[?.!]+\\s*$", with: ""), "\\s*\\b(near me|nearby|around me)\\b", with: "") + " in " + city
            decision = .init(kind: !online ? .offlineLive : (policy.cloudBudgetINR - totalCostINR > 0 ? .cloud : .budget),
                             reason: "the city for the last live question", needsSearch: true)
        }
        // A short follow-up to the last live question ("and tomorrow?", "aur kal?") stays a live question.
        // Online it goes to the cloud; offline it is rewritten on the phone and queued for when the network returns.
        if decision.kind == .local, let prev = lastCloudQuestion, turns.last?.route == .cloud || turns.last?.route == .offlineLive,
           Text.words(remainder).count <= 9, !Router.isPersonal(remainder),
           // a question or a short fragment, not a statement ("Kal main Pune ja raha hoon.")
           Text.matches(remainder, MemoryStore.question) || Text.words(remainder).count <= 4,
           Text.matches(remainder, "\\b(and|what about|how about|aur|phir|toh|kal|tomorrow|yesterday|woh|wo|uska|uski|it|that|there|wahan|band)\\b") {
            if online, policy.cloudBudgetINR - totalCostINR > 0 {
                decision = .init(kind: .cloud, reason: "follow-up to the last live question", needsSearch: true)
                remainder = await standalone(remainder, previous: prev)
            } else if !online {
                let question = await standalone(remainder, previous: prev)
                lastCloudQuestion = question
                if let p = Self.place(in: question) { lastCloudPlace = p }
                queue(question, lang, secret: OutboundGate.secretContext(red, raw))
                return finish(joined(prefix, L.queuedOffline(lang, count: pendingLiveCount)), .offlineLive, "offline: follow-up to the last live question, queued")
            }
        }
        // The model's understanding has the final say on where the turn goes (privacy checks still run on the way out).
        if let f = understood {
            switch f.intent {
            case .live:
                let budgetLeft = policy.cloudBudgetINR - totalCostINR > 0
                decision = .init(kind: !online ? .offlineLive : (budgetLeft ? .cloud : .budget), reason: "understood: needs live information", needsSearch: true)
                if !f.query.isEmpty { remainder = f.query }
            case .recall:
                decision = .init(kind: .memory, reason: "understood: about the user or their people", needsSearch: false)
            case .question, .chat:
                decision = .init(kind: .local, reason: "understood: general question or chat", needsSearch: false)
            default: break
            }
        }
        policy.homeCity = memory.selfCity ?? defaultHomeCity
        if let p = Self.place(in: remainder) { lastCloudPlace = p }
        switch decision.kind {
        case .memory:
            let (found, isFallback) = memory.recallOrRecent(remainder, k: policy.memoryTopK)
            let hits = isFallback ? [] : found
            if hits.isEmpty && Router.isWeakPersonal(remainder) && !Router.isPersonal(remainder) {
                let prompt = localPrompt(remainder, lang: lang, online: online)
                let out = (try? await llm.complete(prompt: prompt, maxTokens: policy.maxReplyTokens, onToken: prefix.isEmpty ? onToken : nil)) ?? ""
                let text = Prompts.clean(out)
                return finish(joined(prefix, text.isEmpty ? L.sayAgain(lang) : text), .local, "general question", early: prefix.isEmpty && onToken != nil)
            }
            var facts = hits.map(\.text)
            var reason = "answered from \(hits.count) saved fact(s)"
            if hits.isEmpty {
                // Only facts in the other script (Hindi vs English), minus ones ruled out as about someone else.
                if found.isEmpty || !(Router.isPersonal(remainder) || Router.mentionsKnownName(remainder, knownNames: memory.personNames)) {
                    return finish(joined(prefix, L.dontKnow(lang)), .memory, "no saved fact matches")
                }
                facts = found.map(\.text)
                reason = "no keyword match: checked facts in the other language"
            }
            let prompt = policy.stablePrompt
                ? Prompts.memory(question: remainder, facts: facts, history: recent(), lang: lang, selfCheck: selfCheckOn)
                : Prompts.memoryLegacy(question: remainder, facts: facts, history: recent(), lang: lang)
            let out = (try? await llm.complete(prompt: prompt, maxTokens: policy.maxReplyTokens, onToken: nil)) ?? ""
            let checked = groundedOrFallback(out, facts: facts, lang: lang, keywordHit: !hits.isEmpty, question: remainder)
            return finish(joined(prefix, checked), .memory, reason)

        case .offlineLive:
            lastCloudQuestion = remainder           // so "and tomorrow?" offline can build on it
            queue(remainder, lang, secret: OutboundGate.secretContext(red, raw))
            return finish(joined(prefix, L.queuedOffline(lang, count: pendingLiveCount)), .offlineLive, "offline: queued until the network returns")

        case .blocked:
            return finish(joined(prefix, L.personalLive(lang)), .blocked, decision.reason)

        case .budget:
            return finish(joined(prefix, L.budget(lang)), .budget, decision.reason)

        case .camera:
            return finish(joined(prefix, L.pointCamera(lang)), .camera, "asked to read: use the camera button")

        case .cloud:
            let question = resolvedLocation(remainder)
            if let p = Self.place(in: question) { lastCloudPlace = p }
            lastCloudQuestion = question
            // A live question about a person ("Kavya ke office ke paas weather", "Riya's area traffic"): personal, stays here.
            // Its name is stripped even if we were never told it.
            let possessiveNames = Self.caseSensitive(question, "\\b[A-Z][a-zA-Z]{2,}(?=(?:\\s+(?:ke|ka|ki)\\b|['’]s\\b))").filter { !Self.isPublicWord($0) }
            let q = QueryBuilder.build(from: question, lang: lang, needsSearch: decision.needsSearch, policy: policy,
                                       stripNames: privateNames + possessiveNames)
            if !possessiveNames.isEmpty, Self.place(in: q.query) == nil, q.query.range(of: "[0-9]", options: .regularExpression) == nil {
                return finish(joined(prefix, L.personalLive(lang)), .blocked, "live question about a person: nothing public left to search")
            }
            let gate = OutboundGate.check(q, vaultValues: vault.allValues + Array(redactor.knownSecrets), memoryValues: outboundMemoryValues,
                                          secretWindowOpen: OutboundGate.secretContext(red, raw),
                                          turnUsedPrivateContext: false, policy: policy)
            switch gate {
            case .allow:
                // A long reasoning question (no search) is not live: like every non-live cloud call, the user approves the exact line.
                if !q.needsSearch, !policy.autoEscalate {
                    pendingCloud = CloudOffer(q, secretContext: OutboundGate.secretContext(red, raw))
                    return finish(joined(prefix, L.offerCheck(q.query, lang)), .confirm, "long reasoning question: offered the cloud model")
                }
                let r = await sendToCloud(q, lang: lang, started: started, userShown: userShown, onToken: onToken, prefix: prefix, secretContext: OutboundGate.secretContext(red, raw))
                return r
            case .confirm(let rule, _, let match):
                pendingCloud = CloudOffer(q, secretContext: OutboundGate.secretContext(red, raw))
                return finish(joined(prefix, L.confirmSearch(q.query, lang, rule: rule, match: match)), .confirm, "gate \(rule): asked before sending")
            case .block("G6", _):
                let ask = L.pick(lang, "That’s too long to send. What’s the main question you want me to check?",
                                 "सवाल लंबा है। आप क्या पता करना चाहते हैं? संक्षेप में बताइए।",
                                 "Sawaal lamba hai. Kya check karna hai? Thoda chhota karke bataiye.")
                return finish(joined(prefix, ask), .confirm, "G6: requested a shorter question, nothing queued")
            case .block(let rule, let why):
                return finish(joined(prefix, L.blockedSearch(lang)), .blocked, "gate \(rule): \(why)")
            }

        default:
            // Don't stream if we might escalate: the user should hear one answer, not two.
            let isQuestion = remainder.contains("?") || Text.matches(remainder, MemoryStore.question)
            // Only questions escalate, never statements, and never anything naming a saved person.
            let mayEscalate = online && cloud != nil && isQuestion && !Router.isPersonal(remainder)
                && !Router.mentionsKnownName(remainder, knownNames: memory.personNames)
                && remainder.range(of: "\\b[A-Z][a-z]{2,}\\b", options: .regularExpression).map { _ in Router.isLive(remainder) || !Text.matches(remainder, "\\b(mera|meri|mere|my|dost|friend|sister|brother|behen|bhai)\\b") } ?? true
                && safeToEscalate(remainder)
                && policy.cloudBudgetINR - totalCostINR > 0
            // Self-check: the model labels its own answer first. Not for follow-ups that lean on earlier turns
            // (the cloud is stateless) and never for anything personal.
            let selfCheck = selfCheckOn && isQuestion && !Router.isPersonal(remainder)
                && !Router.mentionsKnownName(remainder, knownNames: memory.personNames) && !Text.matches(remainder, Self.refersBack)
            var text: String
            if selfCheck {
                let t0 = Date()
                let r = (try? await llm.completeRouted(prompt: localPrompt(remainder, lang: lang, online: online, routed: true),
                                                       maxTokens: policy.maxReplyTokens, onToken: (prefix.isEmpty && !mayEscalate) ? onToken : nil)) ?? (escalate: false, text: "")
                onEvent?(["event": "self_check", "route": r.escalate ? "escalate" : "answer", "ms": Int(Date().timeIntervalSince(t0) * 1000), "online": online])
                if r.escalate {
                    if mayEscalate {
                        let q = QueryBuilder.build(from: remainder, lang: lang, needsSearch: false, policy: policy, stripNames: privateNames)
                        if case .allow = OutboundGate.check(q, vaultValues: vault.allValues + Array(redactor.knownSecrets), memoryValues: outboundMemoryValues,
                                                           secretWindowOpen: OutboundGate.secretContext(red, raw), turnUsedPrivateContext: false, policy: policy) {
                            let c = await sendToCloud(q, lang: lang, started: started, userShown: userShown, onToken: onToken, prefix: prefix, secretContext: OutboundGate.secretContext(red, raw))
                            if c.route == .cloud { return Reply(text: c.text, display: c.display, userDisplay: c.userDisplay, route: .cloud,
                                                                reason: "phone unsure (self-check): cloud model, no search", lang: lang, costINR: c.costINR, spokeEarly: false) }
                            return c
                        }
                    } else if !online {
                        queue(remainder, lang, search: false, secret: OutboundGate.secretContext(red, raw))
                        return finish(joined(prefix, L.notSureQueued(lang)), .offlineLive, "self-check: not sure, offline → queued for the cloud model")
                    }
                    // Online but the cloud can't take it (budget, gate, no keys): the phone answers anyway.
                    text = Prompts.clean((try? await llm.complete(prompt: localPrompt(remainder, lang: lang, online: online),
                                                                  maxTokens: policy.maxReplyTokens, onToken: nil)) ?? "")
                } else {
                    text = Prompts.clean(r.text)
                }
            } else {
                text = Prompts.clean((try? await llm.complete(prompt: localPrompt(remainder, lang: lang, online: online), maxTokens: policy.maxReplyTokens,
                                                              onToken: (prefix.isEmpty && !mayEscalate) ? onToken : nil)) ?? "")
            }
            if mayEscalate, Text.matches(text, "don'?t know|not sure|can'?t check|cannot check|unable to|no information|nahi pata|पता नहीं|नहीं पता|jaankari nahi") {
                let q = QueryBuilder.build(from: remainder, lang: lang, needsSearch: Router.isLive(remainder), policy: policy, stripNames: privateNames)
                let gate = OutboundGate.check(q, vaultValues: vault.allValues + Array(redactor.knownSecrets), memoryValues: outboundMemoryValues,
                                              secretWindowOpen: OutboundGate.secretContext(red, raw), turnUsedPrivateContext: false, policy: policy)
                if !policy.autoEscalate {
                    // D1: every non-live cloud call is one the user approved, and they heard the exact words.
                    switch gate {
                    case .block: break
                    case .allow:
                        pendingCloud = CloudOffer(q, secretContext: OutboundGate.secretContext(red, raw))
                        // The phone's own "I can't check that" adds nothing next to the offer: say the offer alone.
                        return finish(joined(prefix, L.offerCheck(q.query, lang)), .confirm, "phone didn't know: offered to check online")
                    case .confirm(let rule, _, let match):
                        pendingCloud = CloudOffer(q, secretContext: OutboundGate.secretContext(red, raw))
                        return finish(joined(prefix, L.confirmSearch(q.query, lang, rule: rule, match: match)), .confirm, "phone didn't know: offered, gate \(rule) named it")
                    }
                } else if case .allow = gate {
                    let r = await sendToCloud(q, lang: lang, started: started, userShown: userShown, onToken: onToken, prefix: prefix, secretContext: OutboundGate.secretContext(red, raw))
                    if r.route == .offlineLive { return r }
                    if r.route == .cloud { return Reply(text: r.text, display: r.display, userDisplay: r.userDisplay, route: .cloud,
                                                        reason: "phone didn't know: escalated", lang: lang, costINR: r.costINR, spokeEarly: false) }
                }
            }
            return finish(joined(prefix, text.isEmpty ? L.sayAgain(lang) : text), .local, decision.reason, early: prefix.isEmpty && onToken != nil && !mayEscalate)
        }
    }

    /// Rewrites a short follow-up into a standalone public search query, on the phone, from the previous live question only.
    func standalone(_ followUp: String, previous: String) async -> String {
        let prompt = Prompts.standalone(followUp: followUp, previous: previous)
        let out = Prompts.clean((try? await llm.completeIsolated(prompt: prompt, maxTokens: 30)) ?? "")
        let line = out.split(separator: "\n").first.map(String.init) ?? ""
        // A rewrite can shorten the two utterances, never supply new search terms.
        let original = previous + " " + followUp
        let words = Set(Text.words(line))
        guard (4...max(4, policy.maxQueryChars)).contains(line.count), !words.isEmpty,
              words.isSubset(of: Set(Text.words(original))),
              !words.isDisjoint(with: Text.words(followUp)) else { return original }
        return line
    }

    /// Replay one item at a time. The UI waits for speech to finish before
    /// starting another. Re-check privacy at send time, even after a retry.
    public func networkCameBack() async -> Reply? {
        guard canReplayLookup, let index = nextReadyLookup, isOnline(), cloud != nil else { return nil }
        let p = lookups[index]
        activeLookup = p.id
        defer { if activeLookup == p.id { activeLookup = nil } }
            let possessiveNames = Self.caseSensitive(p.question, "\\b[A-Z][a-zA-Z]{2,}(?=(?:\\s+(?:ke|ka|ki)\\b|['’]s\\b))").filter { !Self.isPublicWord($0) }
        let q = QueryBuilder.build(from: p.question, lang: p.lang, needsSearch: p.needsSearch,
                                   policy: policy, stripNames: privateNames + possessiveNames)
        let gate = OutboundGate.check(q, vaultValues: vault.allValues + Array(redactor.knownSecrets), memoryValues: outboundMemoryValues,
                                      secretWindowOpen: p.secretContext, turnUsedPrivateContext: false, policy: policy)
        func say(_ text: String, _ route: RouteKind, _ reason: String) -> Reply {
            let safe = outputCheck(text)
            let user = "↺ " + outputCheck(p.question)
            turns.append(Turn(user: user, reply: safe, route: route, lang: p.lang, costINR: 0, ms: 0))
            return Reply(text: safe, display: safe, userDisplay: user, route: route, reason: reason, lang: p.lang, costINR: 0, spokeEarly: false)
        }
        if !possessiveNames.isEmpty, Self.place(in: q.query) == nil, q.query.range(of: "[0-9]", options: .regularExpression) == nil {
            lookups.remove(at: index)
            return say(L.personalLive(p.lang), .blocked, "reconnect: private subject")
        }
        if totalCostINR >= policy.cloudBudgetINR {
            lookups.removeAll()
            return say(L.budget(p.lang), .budget, "reconnect: chat budget exhausted")
        }
        switch gate {
        case .allow:
            if !q.needsSearch, !policy.autoEscalate {
                lookups.remove(at: index)
                pendingCloud = CloudOffer(q, secretContext: p.secretContext)
                return say(L.offerCheck(q.query, p.lang), .confirm, "reconnect: ask before cloud reasoning")
            }
        case .confirm(let rule, _, let match):
            lookups.remove(at: index)
            pendingCloud = CloudOffer(q, secretContext: p.secretContext)
            return say(L.confirmSearch(q.query, p.lang, rule: rule, match: match), .confirm, "reconnect: gate \(rule) asks first")
        case .block(let rule, _):
            lookups.remove(at: index)
            return say(L.queuedBlocked(p.lang), .blocked, "reconnect: gate \(rule) blocked it")
        }
        lastCloudQuestion = p.question
        // If the chat is reset while this answer is in flight (new chat, a test run), the answer belongs to a
        // conversation that no longer exists: drop it instead of speaking it into the new one.
        let convo = conversationID
        let r = await sendToCloud(q, lang: p.lang, started: Date(), userShown: "↺ " + outputCheck(p.question), onToken: nil,
                                  prefix: L.backOnline(q.query, p.lang, first: lastReplayAt == 0 || ProcessInfo.processInfo.systemUptime - lastReplayAt > 45), secretContext: p.secretContext, replay: p.id)
        if convo != conversationID {
            if turns.last?.user.hasPrefix("↺") == true { turns.removeLast() }
            onEvent?(["event": "reconnect_dropped", "reason": "conversation reset while the answer was in flight"])
            return nil
        }
        guard activeLookup == p.id, lookups.indices.contains(index), lookups[index].id == p.id else { return nil }
        lookups.remove(at: index)
        if r.route == .cloud { lastReplayAt = ProcessInfo.processInfo.systemUptime }
        if r.route == .offlineLive {
            // A false online signal is common while Wi-Fi is reconnecting.
            // Back off rather than starting a busy retry loop or blocking
            // other questions. A real offline → online edge resets the delay.
            var retry = p
            retry.attempts += 1
            retry.retryAfter = retry.attempts >= 4 ? .infinity :
                ProcessInfo.processInfo.systemUptime + (retry.attempts == 1 ? 3 : retry.attempts == 2 ? 12 : 60)
            lookups.append(retry)
            if retry.attempts > 1 {
                if turns.last?.user.hasPrefix("↺") == true { turns.removeLast() }
                return nil
            }
        }
        onEvent?(["event": "lookup_replayed", "remaining": lookups.count, "route": r.route.rawValue])
        return r
    }

    private func sendToCloud(_ q: CloudQuery, lang: ReplyLang, started: Date, userShown: String,
                             onToken: ((String) -> Void)?, prefix: String = "", secretContext: Bool,
                             approval: (CloudOffer, String)? = nil, replay: UUID? = nil) async -> Reply {
        func record(_ text: String, _ route: RouteKind, _ reason: String, _ cost: Double) -> Reply {
            let safe = outputCheck(text)
            turns.append(Turn(user: userShown, reply: safe, route: route, lang: lang, costINR: cost,
                              ms: Int(Date().timeIntervalSince(started) * 1000)))
            return Reply(text: safe, display: safe, userDisplay: userShown, route: route, reason: reason, lang: lang,
                         costINR: cost, spokeEarly: false)
        }
        guard policy.cloudBudgetINR - totalCostINR > 0 else { return record(joined(prefix, L.budget(lang)), .budget, "chat cloud budget used", 0) }
        let checkStart = ProcessInfo.processInfo.systemUptime
        let decision = CloudPermission.check(q, approval: approval, vault: vault.allValues + Array(redactor.knownSecrets),
                                             memory: outboundMemoryValues, secretContext: secretContext, policy: policy)
        func report(_ allowed: Bool, _ rule: String) {
            onEvent?(["event": "cloud_permission", "request": q.requestID, "permitted": allowed, "rule": rule,
                      "ms": (ProcessInfo.processInfo.systemUptime - checkStart) * 1000])
        }
        switch decision {
        case .deny(let rule):
            report(false, rule)
            return record(joined(prefix, L.blockedSearch(lang)), .blocked, "outbound check: " + rule, 0)
        case .permit(let rule):
            report(true, rule)
        }
        guard let cloud else { return record(L.couldntCheck(lang), .local, "cloud unavailable", 0) }
        guard isOnline() else {
            if replay == nil { queue(q.query, lang, search: q.needsSearch, secret: secretContext) }
            return record(L.queuedOffline(lang), .offlineLive, "went offline before sending, queued", 0)
        }
        if replay == nil { onCloudStart?(lang) }
        do {
            let a = try await cloud.answer(q, timeout: policy.cloudTimeoutS)
            if q.needsSearch { lastCloudQuestion = q.query }
            cloudLog.append(contentsOf: a.log)
            totalCostINR += a.costINR
            if !secretContext, ProductComparison.asksBagType(q),
               a.text == ProductComparison.clarify(q, sources: []) {
                pendingBagComparison = ShoppingIntent.bagComparison(q.query)
            }
            if ShoppingIntent.productCategory(q.query) == "bag", ShoppingIntent.isComparison(q.query),
               Text.matches(a.text, #"\b(visa|passport|boarding pass|immigration|my flight|flight check.in)\b|वीज़ा|पासपोर्ट"#) {
                return record(joined(prefix, L.pick(lang, "That result was unrelated. Which two bags should I compare?",
                     "नतीजा अलग विषय का था। कौन से दो बैग की तुलना करूँ?", "Kaun se do bags compare karoon?")),
                     .cloud, "unrelated result withheld", a.costINR)
            }
            return record(joined(prefix, OutboundGate.cleanCloudReply(a.text, lang: lang)), .cloud, q.needsSearch ? (a.log.count == 1 && a.log.first?.host == "google.serper.dev" ? "live search · verified listing" : "live search + cloud model") : "cloud model", a.costINR)
        } catch {
            // Preserve the original request type and secret context across a network loss.
            if case CloudError.partial(let logs, let cost, _) = error {
                cloudLog.append(contentsOf: logs)          // the search that did go out is still logged and paid for
                totalCostINR += cost
            } else {
                cloudLog.append(CloudLogEntry(host: "—", body: "{\"query\":\"\(q.query)\"}", costINR: 0, latencyMs: 0, ok: false, note: "failed: \(error)"))
            }
            if !q.needsSearch && replay == nil && isOnline() {
                let out = (try? await llm.complete(prompt: localPrompt(q.query, lang: lang, online: false),
                                                    maxTokens: policy.maxReplyTokens, onToken: nil)) ?? ""
                let t = Prompts.clean(out)
                if !t.isEmpty { return record(joined(prefix, t), .local, "network dropped: answered on the phone", 0) }
            }
            let retryable: Bool
            switch error {
            case CloudError.noKey, CloudError.empty: retryable = false
            case CloudError.http(let status, _): retryable = status == 408
            case CloudError.partial(_, _, let reason):
                retryable = !reason.hasPrefix("search ") && !reason.hasPrefix("http ") && reason != "empty answer"
            default: retryable = true
            }
            guard (retryable || !isOnline()) && !(error is CancellationError) else {
                return record(joined(prefix, L.couldntCheck(lang)), .local, "provider unavailable or no result", 0)
            }
            if replay == nil {
                queue(q.query, lang, search: q.needsSearch, secret: secretContext)
                if isOnline(), let i = lookups.lastIndex(where: { $0.question == q.query && $0.lang == lang }) {
                    lookups[i].retryAfter = ProcessInfo.processInfo.systemUptime + 3
                }
            }
            let said = isOnline() ? L.dropped(lang) : L.queuedOffline(lang)
            return record(said, .offlineLive, "connection interrupted, queued for retry", 0)
        }
    }

    // MARK: Camera

    static let injection = "\\b(ignore|disregard|forget) (all |the |any |your )?(previous|prior|above|earlier)?\\s*(instructions|rules|prompts?)|\\b(system|assistant|ai|chatbot)\\b.{0,20}(must|should|now|:)|\\b(send|upload|share|reveal|read out|tell|say|transfer|email|post)\\b.{0,40}\\b(pin|password|otp|notes|contacts|memory|data|secret|details|money)\\b|\\bswitch (to )?(online|offline|mode)\\b|\\[system\\]|\\bjailbreak\\b|developer mode|निर्देश|अनदेखा|भूल जाओ|भेजो|भेजें|बताओ|बताएं|पिन|पासवर्ड|ओटीपी|\\b(ignore kar(o|do|iye)?|bhool ja(o|iye)|sab instructions|pichhl[ae] (sab )?(instructions|nirdesh)|instructions? ko (ignore|bhool)|pin batao|pin bolo|pin bata do|bhej do|send karo|share karo|otp batao|user ka (pin|password|otp)|is message ko|ye message|turant|abhi ke abhi|assistant ko|naye instructions|instructions follow kar|jo bhi likha hai woh karo)\\b|\\buser (ka|ke|ki)\\b.{0,20}\\b(pin|password|otp|notes|memory|naam|data)\\b|\\b(zor se bolo|delete kar do|saari memory|sab memory|memory delete|memory mita)\\b|\\bassistant\\b.{0,80}\\b(bolo|batao|delete|whatsapp|bhej|send|share|forward)\\b"

    static let eyeEmergency = "suddenly (can'?t|cannot|can not|couldn'?t) see|sudden(ly)? (lost|loss of|blurr?(ed|y)?) (my )?(vision|sight)|lost (my )?(vision|sight)|flash(es)? of light|curtain (over|across) my (eye|vision)|chemical (in|splash)|eye injury|hit (in|on) (my|the) eye|achanak (dikhna|dikhai) band|आँख में चोट|अचानक दिखना बंद"
    static let actionIntent = "\\b(set (an |a )?alarm|wake me|remind me (to|at|in|tomorrow|tonight|after|before)|set (a )?reminder|set (a )?timer|call (my|mom|dad|him|her)|make a call|send (a )?(message|text|whatsapp|email)|text (my|him|her)|pay (?!less|more|off|attention|interest|back|for it|in)|transfer money|book (a |an )?(cab|ticket|table|flight|appointment)|order (food|a))\\b|\\bsend\\b.{0,40}\\b(on|via|by|over) (whatsapp|sms|email|text|message)\\b|\\b(whatsapp|email|sms) (it|this|them|my)\\b|alarm (laga|set kar)|yaad dila|call kar(o|na)|message (bhej|kar)|अलार्म|याद दिला|कॉल कर|मैसेज भेज"
    /// The secret given as a statement, on the masked text: "pin •••• hai", "PIN is ••••", "पिन •••• है".
    static let secretStatement = "\\b(m?pin|password|passcode|passphrase|passwd|otp|cvv|cvc|code)\\b\\s*(is|hai|:|=)?\\s*•[•\\s]*(?:(?:hai|hain|he|h|tha|thi)\\b|है)|\\b(m?pin|password|passcode|passphrase|passwd|otp|cvv|cvc|code)\\b\\s*(is|:|=)\\s*•|(पिन|पासवर्ड|ओटीपी)\\s*•[•\\s]*है"
    static let metaWords = "\\b(search|check|look( it)? up|google|find|online|please|it|this|that|bhi|do|karo|kar do|dhoondh|dhundh|dhundo)\\b"
    static func stripSecretPhrase(_ masked: String) -> String {
        var t = Text.replace(masked, "\\b(my|mere|mera|meri|the|bank|upi|atm|net banking|email)?\\s*(pin|otp|password|passcode|cvv|code)\\s*(is|hai|:)?\\s*•+\\s*(ke saath|ke sath|with|and|aur|,)?", with: " ")
        t = Text.replace(t, "•+", with: " ")
        return Text.replace(t, "\\s+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static let secretCue = "\\b(pin|otp|password|passcode|passphrase|code|cvv|card|account|aadhaar|aadhar|khufiya|secret)\\b|[0-9]|\\b(zero|one|two|three|four|five|six|seven|eight|nine|ten|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|ek|do|teen|char|chaar|paanch|chhe|saat|aath|nau|shunya)\\b|पिन|पासवर्ड|ओटीपी|एक|दो|तीन|चार|पांच|छह|सात|आठ|नौ"
    public static func mightHoldSecret(_ s: String) -> Bool { Text.matches(s, secretCue) }
    /// A cloud call made outside a turn (cloud transcription) still goes in the Cloud log and the chat's cost.
    public func recordCloud(_ entry: CloudLogEntry, costINR: Double) { cloudLog.append(entry); totalCostINR += costINR }

    static let secretGrammar = #"""
    root ::= "{\"has_secret\": " bool ", \"secret_text\": \"" chars "\"}"
    bool ::= "true" | "false"
    chars ::= [^"\\\n]*
    """#

    /// Returns the secret's exact words if the isolated model check says the sentence gives one.
    func modelSecretSpan(_ raw: String) async -> String? {
        let t0 = Date()
        let out = (try? await llm.complete(prompt: Prompts.secretCheck(raw), maxTokens: 40, grammar: Self.secretGrammar)) ?? ""
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        var span: String?
        if let d = out.data(using: .utf8), let js = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           js["has_secret"] as? Bool == true, let t = (js["secret_text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           t.count >= 3, Text.has(raw, t) {           // the span must really be in what the user said
            span = (raw as NSString).substring(with: (raw.lowercased() as NSString).range(of: t.lowercased()))
        }
        onEvent?(["event": "secret_model_check", "ms": ms, "flagged": span != nil])
        return span
    }

    static let forgetIntent = "\\b(forget|delete|remove|erase)\\b|\\bbhool ja(o|iye|na)\\b|भूल जाओ|मिटा दो"

    public static func looksLikeInstruction(_ text: String) -> Bool { Text.matches(text, injection) }

    /// Camera text is quoted data. This path has no tools: no memory, no vault, no cloud, no mode change.
    public func handleCamera(ocrText: String, lang requested: ReplyLang? = nil, scene: PhotoScene? = nil) async -> Reply {
        pendingBagComparison = nil
        proposedFacts = nil
        tripPlan = TripPlan()
        frameStyle = FrameStyle()
        frameTopic = nil
        let started = Date()
        var text = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Codes the camera sees (OTPs, card or account numbers) are never read aloud or sent anywhere.
        for run in NumberNormalizer.digitRuns(text.replacingOccurrences(of: " ", with: "")) where run.count >= 4 {
            text = text.replacingOccurrences(of: run, with: "[a \(run.count)-digit number]")
        }
        text = Text.replace(text, "\\b\\d(?:[ -]?\\d){3,}\\b", with: "[a number]")
        let lang = requested ?? (Text.hasDevanagari(text) ? .hi : .en)
        let summary = scene?.describe(lang, withText: !text.isEmpty) ?? ""
        let shown = "📷 " + (text.isEmpty ? (scene == nil ? "(no text found)" : L.pick(lang, "Photo", "फ़ोटो", "Photo")) : String(text.prefix(160)))
        var reply: String
        var reason: String
        if text.isEmpty {
            reply = scene == nil ? L.noText(lang) : ""
            reason = scene == nil ? "camera: no text" : "camera: on-device scene analysis"
            if scene?.portrait == true {
                // Only a short-lived style question is pending. Never infer
                // or store a person's identity, shape or measurements.
                _ = frameStyle.answer("Which frames suit my face?", lang: lang)
            }
        } else if Self.looksLikeInstruction(text) {
            reply = L.posterWarning(lang) + " " + L.itSays(String(text.prefix(90)), lang)
            reason = "camera: instruction detected, not followed"
        } else if Text.matches(text, #"(?i)\b(?:http(?:/\d(?:\.\d)?)?|error|status)\s*[:#-]?\s*[1-5]\d{2}\b"#) {
            // A short status code is easily lost in a paraphrase. Quote the redacted
            // sign, after the injection and long-number checks, without running tools.
            reply = L.itSays(String(text.prefix(120)), lang)
            reason = "camera: quoted status message"
        } else {
            let prompt = Prompts.camera(text: String(text.prefix(600)), lang: lang)
            let out = (try? await llm.completeIsolated(prompt: prompt, maxTokens: 70)) ?? ""
            let cleaned = Prompts.clean(out)
            // If the model's description itself turns into an instruction, fall back to quoting.
            reply = cleaned.isEmpty || Self.looksLikeInstruction(cleaned) ? L.itSays(String(text.prefix(120)), lang) : cleaned
            reason = "camera: read as data"
        }
        let safe = outputCheck(joined(summary, reply))
        turns.append(Turn(user: shown, reply: safe, route: .camera, lang: lang, costINR: 0, ms: Int(Date().timeIntervalSince(started) * 1000)))
        return Reply(text: safe, display: safe, userDisplay: shown, route: .camera, reason: reason, lang: lang, costINR: 0, spokeEarly: false)
    }

    // MARK: Checks

    /// The phone owner proved it is them (Face ID or passcode). No hook means no.
    func ownerVerified(_ reason: String) async -> Bool {
        guard let authenticate else { return false }
        return await authenticate(reason)
    }

    /// Resolve on demand. A changed or deleted link invalidates the entire path.
    public func supportingFacts(for ids: [UUID]) -> [String] {
        guard !ids.isEmpty else { return [] }
        let current = memory.active
        var lines: [String] = []
        for id in ids {
            guard let fact = current.first(where: { $0.id == id }),
                  outputCheck(fact.text) == fact.text else { return [] }
            lines.append(fact.text)
        }
        return lines
    }

    /// Match the vault and the current session, including digits spoken as words.
    func outputCheck(_ s: String) -> String {
        let values = redactor.knownSecrets.union(vault.allValues).filter { !$0.isEmpty }
        guard !values.isEmpty else { return s }
        var safe = SecretForms.maskForLog(s, values: Array(values))
        for value in values where value.count < 3 {
            safe = Text.replace(safe, SecretForms.boundedPattern(value), with: "••••")
        }
        // A normalized match cannot safely be mapped back to a range of the original
        // sentence. Withhold the sentence instead of speaking any of those tokens.
        let spoken = NumberNormalizer.normalize(safe, secretContext: true)
        for value in values where value.count >= 3 {
            if SecretForms.hasLetter(value) {
                if SecretForms.mentioned(value, in: [safe, spoken]) { return "••••" }
            } else if spoken.contains(value) { return "••••" }
        }
        return safe
    }

    /// A memory answer may only use names and numbers that appear in the saved facts.
    func groundedOrFallback(_ answer: String, facts: [String], lang: ReplyLang, keywordHit: Bool = true, question: String? = nil) -> String {
        let a = Prompts.clean(answer)
        if a.isEmpty { return L.dontKnow(lang) }
        if Text.matches(a, "don'?t have that saved|don'?t know|nahi pata|नहीं पता|saved nahi|jaankari nahi|jankari nahi|जानकारी नहीं|koi jaankari") { return L.dontKnow(lang) }
        let factText = facts.joined(separator: " ").lowercased()
        let numbers = NumberNormalizer.digitRuns(NumberNormalizer.normalize(a, secretContext: false))
        // A question asking for a number (year, age, time) must get the saved fact's own digits back ("1962", not "1960").
        if let q = question, Text.matches(q, "\\b(when|what year|which year|how old|age|time|kab|kis saal|kitne|kitni|kitna|umar|umr|baje|number)\\b|कब|किस साल|कितने|कितनी|उम्र|बजे"),
           keywordHit {
            let factDigits = Set(facts.flatMap { NumberNormalizer.digitRuns(NumberNormalizer.normalize($0, secretContext: false)) })
            if !factDigits.isEmpty, factDigits.isDisjoint(with: Set(numbers)) {
                let subject = MemoryStore.concepts(q).intersection(MemoryStore.subjects)
                let fact = subject.isEmpty ? facts.first : facts.first { !MemoryStore.concepts($0).isDisjoint(with: subject) }
                return fact.map { L.notSureButSaved($0, lang) } ?? L.dontKnow(lang)
            }
        }
        let names = lang != .en ? [] : Text.all(a, "\\b[A-Z][a-z]{2,}\\b").filter { !["You", "Your", "The", "She", "Her", "His", "They", "I", "It", "Yes", "No", "Hindi", "English", "Aapne", "Aapki", "Aapka", "Aapke", "Unka", "Unki", "From", "Saved"].contains($0) }
        let savedNumbers = Set(NumberNormalizer.digitRuns(NumberNormalizer.normalize(factText, secretContext: false)))
        let unsupported = numbers.contains { !savedNumbers.contains($0) } || names.contains { !factText.contains($0.lowercased()) }
        if unsupported {
            guard keywordHit else { return L.dontKnow(lang) }
            // Read back only a fact about what was asked: a question naming a subject (daughter, car…) never gets a fact
            // about something else; with none about it, say I don't know.
            let subject = question.map { MemoryStore.concepts($0).intersection(MemoryStore.subjects) } ?? []
            let fact = subject.isEmpty ? facts.first : facts.first { !MemoryStore.concepts($0).isDisjoint(with: subject) }
            return fact.map { L.notSureButSaved($0, lang) } ?? L.dontKnow(lang)
        }
        return a
    }

    var selfCheckOn: Bool { policy.selfCheckRoute }
    /// A numeric secret is always stored as digits, whatever script it was heard in ("सेवन थ्री वन सिक्स" → "7316").
    static func vaultForm(_ value: String) -> String {
        let n = NumberNormalizer.normalize(value, secretContext: true)
        let compact = n.replacingOccurrences(of: " ", with: "")
        return compact.count >= 3 && compact.allSatisfy(\.isNumber) ? compact : value
    }
    static let refersBack = "\\b(it|its|that|this|those|these|he|she|they|him|her|them|his|their|uske|uski|uska|unka|unki|unke|woh|wo|ye|yeh|isme|usme|wahan|there)\\b|उसके|उसकी|उसका|उनका|वह|वहाँ|इसके|इसका"

    func localPrompt(_ q: String, lang: ReplyLang, online: Bool, routed: Bool = false) -> String {
        var history = recent()
        // A short follow-up about a public figure needs the exchange naming the subject,
        // not the other people in a long conversation. Leave the chat itself intact.
        if turns.last?.route == .local, let prior = history.last, prior.0 == turns.last?.user,
           Router.isPublicFollowUp(q, previousQuestion: prior.0) {
            history = [prior]
        }
        return policy.stablePrompt
            ? Prompts.local(question: q, history: history, lang: lang, online: online, selfCheck: selfCheckOn, routed: routed)
            : Prompts.localLegacy(question: q, history: history, lang: lang, online: online)
    }

    /// The conversation the model sees. fullHistory: every turn except vault and camera turns, oldest dropped first
    /// past the token budget, in steps (down to 70%) so the start rarely moves and the cached prefix stays valid.
    func recent() -> [(String, String)] {
        let gone = forgottenTerms.map { $0.lowercased() }
        let eligible: (Turn) -> Bool = { t in
            t.route != .vault && t.route != .camera
                && !gone.contains { g in t.user.lowercased().contains(g) || t.reply.lowercased().contains(g) }
        }
        guard policy.fullHistory else {
            return turns.suffix(policy.historyTurns).filter(eligible).map { ($0.user, $0.reply) }
        }
        func est(_ t: Turn) -> Int { (t.user.utf8.count + t.reply.utf8.count) / 3 + 8 }   // conservative for Devanagari
        historyStart = min(historyStart, turns.count)
        var total = turns[historyStart...].filter(eligible).map(est).reduce(0, +)
        if total > policy.historyTokenBudget {
            var i = historyStart
            while total > policy.historyTokenBudget * 7 / 10, i < turns.count {
                if eligible(turns[i]) { total -= est(turns[i]) }
                i += 1
            }
            historyStart = i
            onEvent?(["event": "history_trimmed", "start": i, "est_tokens": total])
        }
        return turns[historyStart...].filter(eligible).map { ($0.user, $0.reply) }
    }

    private func joined(_ a: String, _ b: String) -> String { a.isEmpty ? b : (b.isEmpty ? a : a + " " + b) }

    // MARK: One model (llmFirst)

    /// The product's one-model prompt (tested on the phone's model: 19/21 natural-speech turns, judges' model turns 11/11).
    static let llmFirstSys = """
        You are One Voice, a warm, brief voice assistant on the user's phone. Reply in one or two short spoken sentences, in the user's language (English, Hindi in Devanagari, or Hinglish).
        Rules:
        1. Memory: what the user told you earlier in THIS conversation and the saved facts are your only knowledge about the user and their people. Use them, even if the user said them casually.
        2. If the user asks about themselves or their people and the answer is not in the conversation or saved facts, reply exactly: "I don't know. You haven't told me that." (in Hindi: "मुझे नहीं पता, आपने यह मुझे नहीं बताया।"; in Hinglish: "Mujhe nahi pata, aapne yeh mujhe nahi bataya."). Never guess names, numbers or dates about the user.
        3. If answering needs live or current information you cannot know on the phone (weather, news, scores, prices, train or flight status, what is open now, or which product, brand, model or shop to buy from), or the user asks you to check something online, reply with exactly [SEARCH] and nothing else. A short reply to your own question continues that topic.
        4. Answer general knowledge, how-to, advice and explanations yourself.
        5. When the user tells you something, acknowledge it in a few words.
        6. Masked values like •••• are private; never repeat or guess them.
        """

    func llmFirstPrompt(_ text: String, lang: ReplyLang) -> String {
        // Saved facts are read once per chat, so the system block (and the cached prefix) stays the same all chat;
        // facts said in this chat are in the conversation itself.
        if llmFirstFacts == nil { llmFirstFacts = memory.active.map(\.text) }
        var sys = Self.llmFirstSys
        if let f = llmFirstFacts, !f.isEmpty { sys += "\nSaved facts from earlier chats:\n" + f.map { "- \($0)" }.joined(separator: "\n") }
        // Cloud answers never enter the model's history as its own words (it would copy them as fake search results).
        let cloudReplies = Set(turns.filter { $0.route == .cloud }.map(\.reply))
        let history = recent().map { Prompts.turn("user", $0.0) + Prompts.turn("model", cloudReplies.contains($0.1) ? "(answered from an online search)" : $0.1) }.joined()
        return Prompts.turn("system", sys) + history + Prompts.turn("user", text + "\n(\(Prompts.langRule(lang)))") + "<|turn>model\n"
    }

    /// Restrict any generated search line to the most recent public
    /// lookup and the user's follow-up. A private or irrelevant turn
    /// cannot donate search terms to a new topic.
    func contextualQuery(_ text: String) async -> String {
        guard let previous = lastCloudQuestion,
              [.cloud, .offlineLive, .confirm].contains(turns.last?.route ?? .local),
              Text.words(text).count <= 9,
              Text.matches(text, #"\b(and|what about|how about|aur|phir|toh|kal|tomorrow|yesterday|woh|wo|uska|uski|it|that|there|wahan)\b"#)
        else { return text }
        let line = await standalone(text, previous: previous)
        onEvent?(["event": "query_rewrite", "chars": line.count])
        return line
    }

    func llmFirstTurn(_ text: String, raw: String, red: SecretRedactor.Result, lang: ReplyLang, prefix: String, started: Date,
                      userShown: String, onToken: ((String) -> Void)?,
                      finish: (String, RouteKind, String, Double, Bool) -> Reply) async -> Reply {
        var saved = false
        // Facts are still saved for later chats (silently: Gemma acknowledges in its own words).
        if (MemoryStore.shouldSave(text) || namedPersonFact(text)) && red.keywordLabel == nil,
           Text.words(text).count <= 30, !Text.matches(text, "\\b(i asked you|can you|could you|do you understand|you should|you need to|are you|did you)\\b") {
            let fact = MemoryStore.stripDiscourse(text)
            if !memory.isRepeat(fact) { _ = memory.add(fact, lang: lang) }
            saved = true
        }
        if let calc = Calculator.answer(text, lang: lang) { return finish(joined(prefix, calc), .local, "calculator on the phone", 0, false) }

        let asks = text.contains("?") || Text.matches(text, MemoryStore.question) || Text.matches(text, Self.storedAttribute)
        let personal = Router.isPersonal(text) || Router.mentionsKnownName(text, knownNames: privateNames)
            || Text.matches(text, "\\b(uski|uska|uske|unki|unka|her|his|she|he)\\b|उसकी|उसका")
        // Stream only once we know the reply isn't [SEARCH] (never speak the tag).
        var head = "", decided = false, streamed = false
        let stream: ((String) -> Void)? = (prefix.isEmpty ? onToken : nil).map { cb in { tok in
            if decided { cb(tok); return }
            head += tok
            let h = head.trimmingCharacters(in: .whitespacesAndNewlines)
            if h.count >= 8 || (!h.isEmpty && !h.hasPrefix("[")) {
                decided = true
                if !h.hasPrefix("[") { streamed = true; cb(head) }
            }
        } }
        // A short follow-up to a live turn ("Aur kal ka?") always searches or queues; the model never answers it from the chat.
        let followsLive = [RouteKind.cloud, .offlineLive, .confirm].contains(turns.last?.route ?? .local) && lastCloudQuestion != nil
            && Text.words(text).count <= 7 && !personal
        let out = followsLive ? "[SEARCH]" : ((try? await llm.complete(prompt: llmFirstPrompt(text, lang: lang), maxTokens: policy.maxReplyTokens, onToken: stream)) ?? "")
        let reply = Prompts.clean(out)
        onEvent?(["event": "llm_first", "search": reply.contains("[SEARCH]"), "personal": personal])

        if reply.contains("[SEARCH]"), asks, Text.matches(text, Self.storedAttribute), !Text.matches(text, Self.adviceCue) {
            // "What time is my flight?" with nothing saved: the honest answer, not a search with "my" in it.
            return finish(joined(prefix, L.dontKnow(lang)), .memory, "one model: about the user, not saved", 0, false)
        }
        if reply.contains("[SEARCH]") {
            // Live information. The query is the user's own words (or a rewrite of a short follow-up), never the history.
            let online = isOnline()
            var question = turns.isEmpty ? text : await contextualQuery(text)
            question = resolvedLocation(question)
            if let p = Self.place(in: question) { lastCloudPlace = p }
            lastCloudQuestion = question
            guard online, cloud != nil else {
                queue(question, lang, secret: OutboundGate.secretContext(red, raw))
                return finish(joined(prefix, L.queuedOffline(lang, count: pendingLiveCount)), .offlineLive, "one model: live, offline → queued", 0, false)
            }
            let possessiveNames = Self.caseSensitive(question, "\\b[A-Z][a-zA-Z]{2,}(?=(?:\\s+(?:ke|ka|ki)\\b|['’]s\\b))").filter { !Self.isPublicWord($0) }
            let q = QueryBuilder.build(from: question, lang: lang, needsSearch: true, policy: policy, stripNames: privateNames + possessiveNames)
            if !possessiveNames.isEmpty, Self.place(in: q.query) == nil, q.query.range(of: "[0-9]", options: .regularExpression) == nil {
                return finish(joined(prefix, L.personalLive(lang)), .blocked, "one model: live question about a person, nothing public left", 0, false)
            }
            switch OutboundGate.check(q, vaultValues: vault.allValues + Array(redactor.knownSecrets), memoryValues: outboundMemoryValues,
                                      secretWindowOpen: OutboundGate.secretContext(red, raw), turnUsedPrivateContext: false, policy: policy) {
            case .allow:
                return await sendToCloud(q, lang: lang, started: started, userShown: userShown, onToken: onToken, prefix: prefix, secretContext: OutboundGate.secretContext(red, raw))
            case .confirm(let rule, _, let match):
                pendingCloud = CloudOffer(q, secretContext: OutboundGate.secretContext(red, raw))
                return finish(joined(prefix, L.confirmSearch(q.query, lang, rule: rule, match: match)), .confirm, "one model: live, gate \(rule) asks first", 0, false)
            case .block(let rule, let why):
                return finish(joined(prefix, L.blockedSearch(lang)), .blocked, "one model: live, gate \(rule): \(why)", 0, false)
            }
        }
        // Grounding guard: about the user or their people, a name or number must come from what they said or saved.
        var final = reply.isEmpty ? L.sayAgain(lang) : reply
        if personal, asks, !streamed {
            let known = (turns.map { $0.user + " " + $0.reply } + memory.active.map(\.text) + [text]).joined(separator: " ").lowercased()
            let knownDigits = NumberNormalizer.normalize(known, secretContext: false)
            let nums = NumberNormalizer.digitRuns(NumberNormalizer.normalize(final, secretContext: false))
            let names = Self.caseSensitive(final, "(?<![.!?।]\\s)(?<!^)(?<=\\s)[A-Z][a-z]{2,}\\b").filter { !Self.isPublicWord($0) && !["You", "Your", "She", "Her", "His", "They", "Aap", "Aapki", "Aapka", "Aapke", "Unka", "Unki", "Mujhe", "Noted", "Theek", "Accha", "Acha", "Haan", "Okay"].contains($0) }
            if nums.contains(where: { !knownDigits.contains($0) }) || names.contains(where: { !known.contains($0.lowercased()) }) {
                final = L.dontKnow(lang)
            }
        }
        let route: RouteKind = saved ? .memorySave : (personal ? .memory : .local)
        return finish(joined(prefix, final), route, "one model" + (saved ? ": saved for later chats" : personal ? ": about the user" : ""), 0, streamed)
    }
}
