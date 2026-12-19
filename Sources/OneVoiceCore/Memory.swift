import Foundation

/// One thing the user told us, stored as their own words (secrets already masked).
public struct MemoryFact: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var text: String
    public var savedAt = Date()
    public var superseded = false
    public var lang: ReplyLang
}

/// Honest memory: deterministic retrieval; the model only ever sees the hits.
public final class MemoryStore {
    public private(set) var facts: [MemoryFact] = []
    private let url: URL?

    public init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([MemoryFact].self, from: data) {
            facts = saved
        }
    }

    public var active: [MemoryFact] { facts.filter { !$0.superseded } }

    /// Stage approved facts without overwriting any existing record.
    func addReviewed(_ items: [String], lang: ReplyLang) -> Bool {
        guard !items.isEmpty else { return false }
        let staging = MemoryStore(url: nil)
        staging.facts = facts
        for text in items where !staging.isRepeat(text) {
            guard staging.conflict(for: text) == nil, staging.add(text, lang: lang) == nil else { return false }
        }
        if let url {
            do {
                let data = try JSONEncoder().encode(staging.facts)
                #if os(iOS)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                #else
                try data.write(to: url, options: .atomic)
                #endif
            } catch { return false }
        }
        facts = staging.facts
        return true
    }

    public func clear() { facts = []; persist() }

    /// Forget really deletes: the facts are removed from the file, not just hidden.
    public func forget(_ ids: [UUID]) {
        facts.removeAll { ids.contains($0.id) }
        persist()
    }

    static let relations: Set<String> = ["sister", "brother", "mother", "father", "wife", "husband", "son", "daughter", "friend", "boss"]
    static let namePattern = "\\b(name is|named|called|naam)\\b|नाम"

    /// The same fact said again.
    public func isRepeat(_ text: String) -> Bool {
        let c = Self.concepts(text)
        return !c.isEmpty && active.contains { Self.concepts($0.text) == c }
    }

    /// Same relation, both naming someone, and no correction word: ask before replacing.
    public func conflict(for text: String) -> MemoryFact? {
        guard Text.matches(text, Self.namePattern), !Text.matches(text, Self.correction) else { return nil }
        // The user's own name: "my name is X" vs an earlier "my name is Y".
        let selfName = "^[\\s,.!]*(hi|hello|hey|namaste)?[\\s,.!]*(my name is|i am called|mera naam|मेरा नाम)\\b"
        if Text.matches(text, selfName) {
            return active.last { Text.matches($0.text, selfName) && Self.concepts($0.text) != Self.concepts(text) }
        }
        let rel = Self.concepts(text).intersection(Self.relations)
        guard !rel.isEmpty else { return nil }
        // Two friends (Anya, then Dev) are two people, not a correction; family relations still ask first.
        // An explicit correction ("actually…", "no, …") still replaces through the correction path.
        guard !rel.isSubset(of: ["friend"]) else { return nil }
        // Whose relation it is matters: "Ishita's mother's name is Sunita" never conflicts with "My mother's name is Suman".
        let owner = Self.owner(of: text)
        return active.last { f in
            Text.matches(f.text, Self.namePattern) && !Self.concepts(f.text).intersection(rel).isEmpty
                && Self.concepts(f.text) != Self.concepts(text)
                && Self.sameOwner(owner, Self.owner(of: f.text))
        }
    }

    /// Who a relation fact is about: "self" (my/mera/मेरा), a named person ("ishita" from "Ishita's mother" /
    /// "Ishita ki mummy"), "other" (her/his/friend's/uski…), or nil when it can't tell.
    static func owner(of text: String) -> String? {
        let relationWords = "mother|mom|mummy|maa|father|dad|papa|sister|brother|wife|husband|son|daughter|friend|uncle|aunt|behen|bhai|beti|beta|dost|nani|dadi|nana|dada|mausi|chacha|chachi"
        if let m = Text.all(text, "\\b([A-Za-z]{3,})(?:'s|’s)\\s+(?:\(relationWords))").first {
            let name = m.split(separator: "'").first.map(String.init)?.split(separator: "’").first.map(String.init)?.lowercased() ?? ""
            if !["my", "your", "her", "his", "their", "our", "friend", "sister", "brother", "mother", "father"].contains(name) { return name }
        }
        if let m = Text.all(text, "\\b([A-Z][a-z]{2,})\\s+(?:ki|ka|ke)\\s+(?:\(relationWords))").first,
           let name = m.split(separator: " ").first.map({ String($0).lowercased() }), !["meri", "mera", "mere", "uski", "uska"].contains(name) {
            return name
        }
        if Text.matches(text, "\\b(her|his|their|friend'?s|friend’s|uski|uska|uske|unki|unka|unke|dost ki|dost ka|dost ke)\\b") { return "other" }
        if Text.matches(text, "\\b(my|mera|meri|mere)\\b|मेरा|मेरी|मेरे") { return "self" }
        return nil
    }

    static func sameOwner(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return true }      // can't tell: keep asking, as before
        return a == b
    }

    /// Where the user lives, if they said so ("I live in Pune", "My name is Aman and I live in Indiranagar, Bengaluru").
    public var selfCity: String? {
        for f in active.reversed() {
            let t = f.text
            if let m = Text.all(t, "\\b(?:i live in|i stay in|i'm based in|i am based in|i'm from|i am from|i live at)\\s+[A-Za-z ,]+").first {
                let place = Text.replace(m, "^.*?\\b(?:in|at|from)\\s+", with: "")
                let last = place.split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                let city = Text.replace(last, "\\s+(and|but|with|since|for)\\b.*$", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
                if !city.isEmpty, city.split(separator: " ").count <= 3 { return city }
            }
            if let m = Text.all(t, "\\b(?:main|mai|hum)\\s+([A-Z][a-z]+)\\s+(?:mein|me)\\s+(?:rehta|rehti|rahta|rahti|rehte)\\b").first,
               let w = m.split(separator: " ").dropFirst().first { return String(w) }
        }
        return nil
    }

    /// People's names the user told us, so they can be stripped from any cloud query.
    public var personNames: [String] {
        var out = Set<String>()
        for f in active {
            for m in Text.all(f.text, "(?:name is|named|called|naam hai|naam|नाम है|नाम)\\s+([A-Za-z\\u0900-\\u097F]{2,})") {
                if let last = m.split(separator: " ").last { out.insert(String(last).lowercased()) }
            }
            // In "meri behen Pune mein rehti hai", Pune is the location.
            // An explicit "name is Pune" still wins via the first pattern.
            for m in Text.all(f.text, "(?:sister|brother|mother|father|wife|husband|son|daughter|friend|boss|colleague|neighbour|neighbor|cousin|behen|bhai|beti|beta|dost|saheli|padosi|padosan)\\s+([A-Z][a-z]{2,})\\b(?!\\s+(?:mein|me|में)\\s+(?:reht|raht|रहत))") {
                if let last = m.split(separator: " ").last { out.insert(String(last).lowercased()) }
            }
        }
        out.subtract(["is", "hai", "my", "the", "and"])
        out = out.filter { !Self.notNames.contains($0) && !Self.stop.contains($0) && Self.synonyms[$0] == nil }
        return Array(out)
    }

    /// Common words the relation pattern can catch ("my sister lives…") that are never names.
    static let notNames: Set<String> = [
        "lives", "live", "works", "work", "stays", "stay", "has", "have", "had", "was", "were", "likes", "loves", "studies",
        "got", "from", "for", "will", "can", "said", "goes", "went", "just", "also", "with", "here", "there", "they", "them",
        "then", "than", "now", "not", "but", "all", "our", "your", "his", "her", "its", "are", "been", "being", "does",
        "doing", "named", "called", "who", "whose", "whom", "too", "who's", "rehti", "rehta", "rahti", "rahta", "karti",
        "karta", "jaati", "jaata", "jati", "jata", "wala", "wali", "abhi", "bhi", "aur", "nahi", "nahin", "yahan", "wahan",
    ]

    private func persist() {
        guard let url, let data = try? JSONEncoder().encode(facts) else { return }
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])   // encrypted while the phone is locked
        #else
        try? data.write(to: url, options: [.atomic])
        #endif
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true      // never copied to iCloud backup
        try? u.setResourceValues(values)
    }

    // MARK: Saving

    static let explicit = "\\b(remember|note (this|that|down)|save (this|that|these)( facts?)?|take (this|it|these) as (a )?facts?|keep (this|it) in mind|yaad rakh(na|o|iye)?|note kar( lo|o)?|dhyan rakh(na)?)\\b|याद रख|नोट कर|रिमेंबर|रिमेम्बर"
    static let question = "\\?|\\b(tell me|give me|explain|batao|bataiye|bata do|sunao|suna do|samjhao)\\b|बताओ|बताइए|सुनाओ|समझाओ|^\\s*(what|who|where|when|which|how|why|do you|did i|can you|is|are|kya|kaun|kahan|kab|kaise|kitna|kitne|kyun)\\b|\\b(kya|kaun|kahan|kab|kaise|kitna|kitne|kis|kisko|kiska|kiski|kiske|kise|kaunsi|kaunsa|kaunse|konsi|konsa|kitni|kahaan|kidhar)\\b|किस|क्या|कौन|कहाँ|कहां|कब|कैसे|कितना|कितने"
    static let firstPersonFact = "^\\s*(my|i am|i'm|im|i live|i work|i have|i like|i love|i prefer|i was born|i study|i stay|i take|i usually|i always|i normally|i go|i eat|i drink|i use|i wear|i need|i was|i got|i drive|i own|i speak|i play|i walk|i sleep|i wake|i visit|i teach|i don't eat|i do not eat|i don't drink|i can't eat|actually my|actually i|no,? my|mera|meri|mere|main|mai|mujhe|maine|actually mera|actually meri)\\b|^\\s*(मेरा|मेरी|मेरे|मैं|मुझे|मैंने)"
    /// Habits said mid-sentence: "Every night I take…", "roz main dawai leta hoon", "रोज़ मैं दवा लेती हूँ".
    static let habitFact = "\\bi (take|usually|always|normally|eat|drink|wear|go to|use)\\b|\\b(main|mai|mein)\\b.*\\b(leta|leti|lete|jata|jati|jaata|jaati|khata|khati|khaata|khaati|peeta|peeti|pita|piti|rehta|rehti|rahta|rahti|karta|karti|pehenta|pehenti|pehnta|pehnti|chalata|chalati|uthta|uthti|sota|soti)\\s+(hoon|hun|hu|hoo|hu+n)\\b|मैं.*(लेता|लेती|जाता|जाती|खाता|खाती|पीता|पीती|रहता|रहती|करता|करती|पहनता|पहनती|चलाता|चलाती|उठता|उठती|सोता|सोती)\\s*(हूँ|हूं|हू)|\\b(mujhe|muje)\\b.*\\b(allergy|allergic|elarji)\\b|मुझे.*(एलर्जी|ऐलर्जी)"
    /// "I need to know…", "I want…", "can you…": a request, not a fact about the user.
    static let request = "^\\s*i (need|want|would like|wanna) (to (know|find|check|ask|see|get|book|call|send|buy|order|learn|understand|search|make|write|cook)|you|help|some help|a recipe|information|info|directions)\\b|\\b(i was wondering|i wonder|can you|could you|would you|will you|please tell|help me|tell me)\\b|^\\s*i (go|use|need|got|was)\\s*$|\\b(check|search|dhoondh|dhundh|google|look up)\\s*(karo|kar do|kijiye|kariye|karna|kar ke|online|it)?\\b.*$|\\b(online|internet)\\b"
    static let correction = "\\b(actually|sorry|no wait|correction|galat|nahi nahi|asal mein)\\b|असल में|गलत"

    /// Discourse fillers that open a sentence: "Acha sun,", "So, by the way,", "देखो,", "और हाँ,". Stripped one at a time.
    /// Not "actually" / "asal mein" / "galat": those mark a correction and are kept.
    static let discourse = "^[\\s,!.…:;।-]*(?:acha|accha|achha|achcha|acchha|suno|suniye|sun(?=[\\s,!.…:;।-]+(?:na|lo|meri|mera|mere|main|mai|mujhe|maine|ek|yaar|toh|to)\\b|[,!.…:;।])|haanji|haan ji|haan|toh|to(?=[\\s,]+(?:main|mai|mera|meri|mere|mujhe|maine|ab|phir|woh|wo)\\b|,)|aur|and|also|by the way|btw|so|yeah|yea|well|dekho|dekhiye|listen|ek baat(?: (?:batau|bataun|bataoon|sun|suno|hai|bolu|bolun))?|arre|arey|arrey|yaar|hmm+|hm+|umm*|ok|okay|okk|hi|hello|hey|namaste|अच्छा|सुनो|सुनिए|सुन|देखो|देखिए|और|हाँ|हां|हाँजी|हाँ जी|तो|अरे|यार|हम्म|ओके|नमस्ते|हाय)(?:[\\s,!.…:;।-]+|$)"

    /// The sentence without its opening fillers ("Acha, meri beti…" → "Meri beti…"); the original if nothing is left.
    public static func stripDiscourse(_ text: String) -> String {
        var t = text
        for _ in 0..<6 {
            let next = Text.replace(t, discourse, with: "")
            if next == t { break }
            t = next
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t != text.trimmingCharacters(in: .whitespacesAndNewlines) else { return text }
        guard !Text.words(t).isEmpty else { return text }
        if let f = t.first, f.isLowercase { t = f.uppercased() + t.dropFirst() }
        return t
    }

    /// "Oh, meri beti ka naam X hai": a short lead-in, then a first-person possessive and a copula in the same clause.
    static let leadInFact = "^\\s*(?!(?:if|when|whenever|before|after|because|since|while|unless|agar|jab|kyunki|अगर|जब)\\b)[^,.?!।]{1,25},\\s*(?:(?:my|mera|meri|mere)\\b|(?:मेरा|मेरी|मेरे)\\s)[^.?!।]*?(?:\\b(?:is|was|are|were|hai|hain|tha|thi)\\b|है|हैं|था|थी)"
    /// "कल सुबह मुझे…", "Aaj main…": a time phrase before the first-person word.
    static let timeLead = "^\\s*(?:kal|aaj|parson|parso|कल|आज|परसों)(?:\\s+(?:subah|shaam|sham|raat|dopahar|सुबह|शाम|रात|दोपहर))?[\\s,]+"

    /// A save request asked as a question: "Can you remember (the fact) that my…", "Please note this fact: my…".
    static let saveAsk = "\\b(can|could|will|would)\\s+you\\s+(please\\s+)?(remember|note|save|keep in mind|yaad rakh\\w*)\\s+(this\\s+|the\\s+)?(fact\\s+)?(that\\s+)?[,:]?\\s*(my|mera|meri|mere|i|i'm|i am|main)\\b"
    static let saveLeadIn = "^\\s*((can|could|will|would)\\s+you\\s+)?(please\\s+)?(remember|note( down)?|save|keep in mind|take|yaad rakh\\w*)(\\s+(this|it|these|the))?(\\s+as)?(\\s+a)?(\\s+(fact|facts))?(\\s+that)?\\s*[,:]?\\s*(?=\\S)"
    /// The fact itself, without "remember this fact," / "can you remember the fact that" and a trailing "?".
    public static func stripSaveLeadIn(_ text: String) -> String {
        let t = Text.replace(text, saveLeadIn, with: "")
        guard Text.words(t).count >= 3 else { return text }
        return Text.replace(t, "\\s*[?]+\\s*$", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Asking for something ("… plan banao", "… बताओ", "… bhej do") is never a fact to save.
    static let hindiRequest = "(बनाओ|बना दो|बनाइए|बताओ|बता दो|बताइए|करो|कर दो|कीजिए|दो|दीजिए|भेजो|भेज दो|ढूंढो|ढूँढो|सुनाओ|लिखो|लिख दो)[\\s।?!.]*$|\\b(banao|bana do|banaiye|batao|bata do|bataiye|karo|kar do|kijiye|bhejo|bhej do|dhundho|dhoondho|sunao|likho|likh do)\\b[\\s?!.]*$"
    public static func shouldSave(_ text: String) -> Bool {
        if Text.matches(text, hindiRequest) && !Text.matches(text, "\\b(yaad rakh|remember|note kar)|याद रख|नोट कर") { return false }
        if Text.matches(text, explicit) { return true }
        let t = stripDiscourse(text)
        let words = Set(Text.words(t))
        if !words.isDisjoint(with: ["सुझाओ", "सुझाइए"])
            || (!words.isDisjoint(with: ["suggest", "recommend", "सजेस्ट", "सुझाना"])
                && !words.isDisjoint(with: ["mujhe", "muje", "karo", "karna", "kijiye", "please", "मुझे", "करो", "करना", "कीजिए"])) {
            return false
        }
        let core = Text.replace(t, timeLead, with: "")
        guard Text.matches(core, firstPersonFact) || Text.matches(t, habitFact) || Text.matches(t, leadInFact),
              !Text.matches(t, question), !Text.matches(t, request) else { return false }
        // Needs a verb of being/having, so "my head hurts" style chatter still saves but bare "my" fragments don't.
        return t.split(separator: " ").count >= 3
    }

    /// Saves the fact; if it corrects an earlier one, marks that one superseded and returns it.
    @discardableResult
    public func add(_ text: String, lang: ReplyLang) -> MemoryFact? {
        var replaced: MemoryFact?
        let clean = Text.replace(Self.stripDiscourse(text), "^[\\s,.]*(hi|hello|hey|namaste)?[,!. ]*(please |ok |okay )?(remember( that)?|yaad rakh(na|o)?( ki)?|note (this|that)( down)?:?)\\s*", with: "")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.")))
        let isCorrection = Text.matches(text, Self.correction)
        let cleanNoGreeting = Text.replace(clean, "^\\s*(hi|hello|hey|namaste|ok|okay)[,!. ]+", with: "")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.!")))
        let newConcepts = Self.concepts(cleanNoGreeting).subtracting(["name"])
        // A correction, or the same subject said again, replaces the closest earlier fact.
        if let idx = facts.indices.reversed().first(where: { i in
            !facts[i].superseded && Self.overlap(newConcepts, Self.concepts(facts[i].text).subtracting(["name"])) >= (isCorrection ? 1 : 2)
        }) {
            facts[idx].superseded = true
            replaced = facts[idx]
        }
        facts.append(MemoryFact(text: cleanNoGreeting.isEmpty ? text : cleanNoGreeting, lang: lang))
        persist()
        return replaced
    }

    /// Edit the exact fact that supplied a correction's subject. A shared verb
    /// or negation alone must never retire an unrelated memory.
    func replaceFact(_ old: MemoryFact, with text: String) {
        guard let index = facts.firstIndex(where: { $0.id == old.id && !$0.superseded }) else { return }
        facts[index].superseded = true
        facts.append(MemoryFact(text: text, lang: old.lang))
        persist()
    }

    // MARK: Recall

    static let stop: Set<String> = [
        "what", "whats", "is", "are", "was", "the", "a", "an", "my", "me", "i", "you", "your", "do", "did", "does", "of", "to",
        "in", "on", "and", "or", "tell", "please", "can", "know", "about", "it", "that", "this", "remember", "s",
        "kya", "hai", "hain", "mera", "meri", "mere", "ka", "ki", "ke", "ko", "mein", "batao", "bata", "tha", "thi",
        "maine", "mujhe", "aap", "tum", "se", "bhi", "toh", "who", "where", "when", "which", "how", "tumhe", "pata",
        "क्या", "है", "मेरा", "मेरी", "मेरे", "का", "की", "के", "को", "में", "बताओ", "था", "थी", "मैंने",
        "मुझे", "muje", "remind", "yaad", "dilao", "anything", "something", "kuch", "कुछ", "हैं", "कौन", "कहाँ", "कहां",
        "कब", "कैसे", "कितना", "कितने", "कितनी", "kitni", "kaunsa", "kaunsi", "konsa", "konsi", "कौनसा", "कौनसी", "कौन सा",
        // "Main kaunsi dawai leta hoon?" must match the medicine fact, not "Main Ravi hoon…" on "main" + "hoon".
        "main", "mai", "hoon", "hun", "hu", "मैं", "हूँ", "हूं", "aur", "और", "i'm", "im", "am",
    ]

    /// Synonyms across English, Hinglish and Hindi map to one concept word.
    static let synonyms: [String: String] = [
        "sister": "sister", "behen": "sister", "bahen": "sister", "didi": "sister", "बहन": "sister", "दीदी": "sister", "sis": "sister",
        "brother": "brother", "bhai": "brother", "bhaiya": "brother", "भाई": "brother",
        "mother": "mother", "mom": "mother", "mum": "mother", "maa": "mother", "mummy": "mother", "माँ": "mother", "मां": "mother", "मम्मी": "mother",
        "father": "father", "dad": "father", "papa": "father", "pitaji": "father", "पापा": "father", "पिता": "father", "पिताजी": "father",
        "wife": "wife", "patni": "wife", "पत्नी": "wife", "husband": "husband", "pati": "husband", "पति": "husband",
        "son": "son", "beta": "son", "बेटा": "son", "daughter": "daughter", "beti": "daughter", "बेटी": "daughter",
        "friend": "friend", "dost": "friend", "दोस्त": "friend", "boss": "boss", "manager": "boss",
        "birthday": "birthday", "janamdin": "birthday", "bday": "birthday", "जन्मदिन": "birthday",
        "city": "city", "shehar": "city", "sheher": "city", "शहर": "city", "live": "live", "lives": "live", "rehta": "live",
        "rehti": "live", "rahta": "live", "rahti": "live", "रहता": "live", "रहती": "live", "stay": "live",
        "work": "work", "job": "work", "office": "work", "kaam": "work", "naukri": "work", "company": "work", "काम": "work",
        "favourite": "favourite", "favorite": "favourite", "pasand": "favourite", "पसंद": "favourite", "like": "favourite", "love": "favourite",
        "coffee": "coffee", "chai": "tea", "tea": "tea", "चाय": "tea", "kofi": "coffee", "कॉफी": "coffee",
        "food": "food", "khana": "food", "खाना": "food", "dog": "dog", "kutta": "dog", "कुत्ता": "dog", "pet": "dog",
        "car": "car", "gaadi": "car", "gadi": "car", "गाड़ी": "car", "phone": "phone", "number": "number",
        "doctor": "doctor", "allergy": "allergy", "allergic": "allergy", "blood": "blood", "medicine": "medicine", "dawai": "medicine", "दवाई": "medicine",
        "school": "school", "college": "school", "flight": "flight", "trip": "trip", "meeting": "meeting", "plan": "plan",
        "tomorrow": "tomorrow", "kal": "tomorrow", "anniversary": "anniversary", "bank": "bank", "age": "age", "umar": "age", "उम्र": "age",
        "called": "name", "naam": "name", "नाम": "name", "name": "name", "named": "name",
    ].merging(extraSynonyms) { base, _ in base }

    /// Cross-language pairs, so a Hindi question finds an English fact and the other way round.
    static let extraSynonyms: [String: String] = [
        "colour": "colour", "color": "colour", "colours": "colour", "rang": "colour", "रंग": "colour",
        "car": "car", "cars": "car", "gaadi": "car", "gadi": "car", "gaari": "car", "गाड़ी": "car", "गाडी": "car", "कार": "car",
        "school": "school", "college": "school", "class": "school", "grade": "school", "std": "school", "standard": "school",
        "kaksha": "school", "कक्षा": "school", "क्लास": "school", "स्कूल": "school", "कॉलेज": "school",
        "birthday": "birthday", "janamdin": "birthday", "janmdin": "birthday", "bday": "birthday", "जन्मदिन": "birthday", "बर्थडे": "birthday",
        "medicine": "medicine", "medicines": "medicine", "medication": "medicine", "tablet": "medicine", "tablets": "medicine", "pill": "medicine",
        "pills": "medicine", "dawai": "medicine", "dawa": "medicine", "davai": "medicine", "dava": "medicine", "goli": "medicine",
        "दवाई": "medicine", "दवा": "medicine", "दवाइयाँ": "medicine", "गोली": "medicine",
        "phone": "phone", "mobile": "phone", "cell": "phone", "फोन": "phone", "फ़ोन": "phone", "मोबाइल": "phone",
        "address": "address", "pata": "address", "पता": "address", "ghar": "home", "home": "home", "house": "home", "घर": "home",
        "office": "work", "daftar": "work", "दफ्तर": "work", "दफ़्तर": "work", "ऑफिस": "work",
        "neighbour": "neighbour", "neighbor": "neighbour", "neighbours": "neighbour", "neighbors": "neighbour",
        "padosi": "neighbour", "padosan": "neighbour", "पड़ोसी": "neighbour", "पड़ोसन": "neighbour", "पडोसी": "neighbour",
        "dog": "dog", "dogs": "dog", "puppy": "dog", "kutta": "dog", "kutte": "dog", "कुत्ता": "dog", "कुत्ते": "dog", "डॉग": "dog",
        "cat": "cat", "kitten": "cat", "billi": "cat", "बिल्ली": "cat", "pet": "dog",
        "food": "food", "khana": "food", "khaana": "food", "खाना": "food", "dish": "food",
        "favourite": "favourite", "favorite": "favourite", "fav": "favourite", "pasand": "favourite", "pasandida": "favourite",
        "pasandeeda": "favourite", "पसंद": "favourite", "पसंदीदा": "favourite", "फेवरेट": "favourite",
        "allergy": "allergy", "allergic": "allergy", "allergies": "allergy", "elarji": "allergy", "एलर्जी": "allergy", "ऐलर्जी": "allergy",
        "wife": "wife", "biwi": "wife", "patni": "wife", "पत्नी": "wife", "बीवी": "wife",
        "sister": "sister", "behen": "sister", "bahen": "sister", "behan": "sister", "बहन": "sister",
        "son": "son", "beta": "son", "बेटा": "son", "daughter": "daughter", "beti": "daughter", "बेटी": "daughter",
        "night": "night", "raat": "night", "रात": "night", "morning": "morning", "subah": "morning", "सुबह": "morning",
        "blood": "blood", "khoon": "blood", "खून": "blood",
        // Diet: "Do I eat chicken?" / "क्या मैं मांस खाता हूँ?" finds "I'm non-veg" ("non-veg" splits into "non" + "veg").
        "veg": "diet", "nonveg": "diet", "vegetarian": "diet", "vegan": "diet", "eggetarian": "diet", "non": "diet",
        "chicken": "diet", "mutton": "diet", "fish": "diet", "egg": "diet", "eggs": "diet", "meat": "diet", "beef": "diet",
        "pork": "diet", "prawn": "diet", "prawns": "diet", "seafood": "diet", "maas": "diet", "maans": "diet", "gosht": "diet",
        "anda": "diet", "ande": "diet", "machli": "diet", "machhli": "diet", "shakahari": "diet", "mansahari": "diet",
        "मांस": "diet", "माँस": "diet", "चिकन": "diet", "मटन": "diet", "मछली": "diet", "अंडा": "diet", "अंडे": "diet",
        "शाकाहारी": "diet", "मांसाहारी": "diet", "नॉनवेज": "diet", "वेज": "diet", "गोश्त": "diet",
        // English loanwords said in Hindi: "When is my meeting?" finds "मेरी मीटिंग कल शाम five बजे है".
        "मीटिंग": "meeting", "meetings": "meeting", "फ्लाइट": "flight", "फ़्लाइट": "flight", "flights": "flight",
        "ट्रिप": "trip", "प्लान": "plan", "डॉक्टर": "doctor", "डाक्टर": "doctor",
    ]

    static func concepts(_ s: String) -> Set<String> {
        Set(Text.words(s).compactMap { w -> String? in
            if let c = synonyms[w] { return c }
            if stop.contains(w) || w.count < 3 { return nil }
            return w
        })
    }

    static func overlap(_ a: Set<String>, _ b: Set<String>) -> Int { a.intersection(b).count }

    /// "What did I tell you?" style questions return the most recent facts.
    static let recapQuestion = "what (all )?did i (tell|say)|what do you know about me|maine (kya|kya kya) bataya|mere baare mein|मैंने क्या बताया|मेरे बारे में"

    /// Reserve the overview for a whole, general question. A named subject
    /// ("What do you know about Meher?") must go through subject retrieval.
    static func isOverview(_ text: String) -> Bool {
        let question = Text.words(stripDiscourse(text)).joined(separator: " ")
        // Read back saved facts word for word: a model summary mixed people up ("your name is Ishita").
        guard Text.words(question).count <= 14 else { return false }
        return Text.matches(question, "^(what (all )?do you (know|remember) about me|"
            + "mere (baare|bare) (mein|me) kya (kya )?(jaanti|jaante|janti|jante) (ho|hain))$")
            || Text.matches(question, "\\b(what (all )?(do )?you (know|remember) about me|(tell me )?(everything|all|whatever) (that )?you (know|remember) about me|what all you know about me)\\b"
            + "|\\bmere (baare|bare|bareme|baareme) ?(mein|me|main|mai)? (tum |aap |tumhe |aapko )?(kya|kya kya|kitna) (kya )?(jaant\\w*|jant\\w*|pata|maloom|malum|yaad)\\b"
            + "|मेरे बारे में (तुम |आप |तुम्हें |आपको )?(क्या|कितना) (क्या )?(जानत|पता|मालूम|याद)")
            && !Text.matches(question, "\\b(pin|otp|password|passcode)\\b")
    }

    /// Include an introduction or relationship even after many unrelated saves.
    /// Read back only active facts, using their exact wording to avoid inventing details.
    func overview(limit: Int) -> [String] {
        let pool = active
        guard limit > 0 else { return [] }
        let anchor = pool.last { Text.matches($0.text, Self.namePattern) }
            ?? pool.last { !Self.concepts($0.text).isDisjoint(with: Self.relations) }
        var chosen = anchor.map { [$0] } ?? []
        for fact in pool.reversed() where chosen.count < limit && fact.id != anchor?.id {
            chosen.append(fact)
        }
        return chosen.map { $0.text }
    }

    /// nil leaves the question to regular recall. An empty result means the
    /// requested family link is unknown and must not be inferred from other people.
    func identityFacts(for question: String) -> [String]? {
        let words = Text.words(question)
        let isIdentity = Text.matches(question, #"\b(who|whose|name|naam|kaun)\b|कौन|नाम"#)
        guard isIdentity else { return nil }
        if let link = Self.possessives(question).first(where: { Self.relations.contains($0.thing) }) {
            // "Maya's mother" and "my mother" have different owners. Require the
            // relationship itself in the same fact, even if both names are saved.
            let explicit = active.last { fact in
                Self.possessives(fact.text).contains { $0.owner == link.owner && $0.thing == link.thing }
            }
            if let explicit { return [explicit.text] }
            let names = personNames
            let knownOwner = names.contains(link.owner) || Self.relations.contains(link.owner)
                || (Text.hasDevanagari(link.owner) && (names.contains(Assistant.latinize(link.owner))
                    || Assistant.devanagariMentions(link.owner, names: names)))
            return knownOwner ? [] : nil
        }
        guard words.count == 3, words[0] == "who", words[1] == "is",
              personNames.contains(words[2]) else { return nil }
        // "Who is Maya?" asks for the introduction, not a later age or birthday.
        let name = NSRegularExpression.escapedPattern(for: words[2])
        if let intro = active.last(where: {
            Text.matches($0.text, "(?:name is|named|called|naam(?: hai)?|नाम(?: है)?)\\s+" + name + "\\b")
        }) { return [intro.text] }
        return nil
    }

    /// What a recap question is about ("What did I tell you about my daughter / Ananya?"): subject concepts and
    /// known names. Empty for a plain recap ("What do you know about me?") or a question that is not a recap.
    func recapSubject(_ query: String) -> Set<String> {
        guard Text.matches(query, Self.recapQuestion) else { return [] }
        let names = Set(personNames)
        return Self.concepts(query).filter { Self.subjects.contains($0) || names.contains($0) }
    }

    public func recall(_ query: String, k: Int) -> [MemoryFact] {
        let pool = active
        let about = recapSubject(query)
        if !about.isEmpty {
            // A recap about someone or something: only facts about it, plus facts naming the person those facts name
            // ("my daughter is Ananya" links "Ananya is 7"). Never the latest facts about something else.
            let direct = pool.filter { !Self.concepts($0.text).isDisjoint(with: about) }
            let linked = about.union(personNames.filter { n in direct.contains { Text.words($0.text).contains(n) } })
            return Array(pool.filter { !Self.concepts($0.text).isDisjoint(with: linked) }.suffix(k))
        }
        if Text.matches(query, Self.recapQuestion) { return Array(pool.suffix(k)) }
        let q = Self.concepts(query)
        guard !q.isEmpty else { return [] }
        let scored = pool.enumerated().map { (i, f) in (f, Self.score(query: query, q: q, fact: f.text), i) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 > $1.2 }
        return Array(scored.prefix(k).map(\.0))
    }

    /// Keyword hits; if there are none, the most recent facts in the other script (Hindi vs Latin), so the
    /// model can match across languages ("मेरा पसंदीदा रंग" vs "my favourite colour"). `fallback` says which one it is.
    /// Facts that shared words with the question but were ruled out (about someone or something else) are never
    /// sent back as fallback. Use the fallback only for a clearly personal question.
    public func recallOrRecent(_ query: String, k: Int) -> (hits: [MemoryFact], fallback: Bool) {
        let hits = recall(query, k: k)
        if !hits.isEmpty { return (hits, false) }
        // A recap about a subject already searched both scripts by concept: nothing about it means nothing to show.
        if !recapSubject(query).isEmpty { return ([], false) }
        let q = Self.concepts(query)
        let queryHindi = Text.hasDevanagari(query)
        let others = active.filter { f in
            Text.hasDevanagari(f.text) != queryHindi && Self.overlap(q, Self.concepts(f.text)) == 0
        }
        let recent = Array(others.suffix(k))
        return (recent, !recent.isEmpty)
    }

    /// Words that describe a thing rather than name it. Sharing only these is not a match:
    /// "What colour is my car?" must not pick "my favourite colour is maroon".
    static let attributes: Set<String> = ["name", "colour", "number", "birthday", "age", "favourite", "phone", "address"]
    /// People, pets and things a question can be about (concept words from `synonyms`).
    static let subjects: Set<String> = Set(synonyms.values).subtracting(attributes)
        .subtracting(["live", "work", "tomorrow", "plan", "meeting", "trip", "flight", "night", "morning", "food", "coffee", "tea"])

    /// Overlap score, or 0 when the fact is about a different person or thing than the question.
    static func score(query: String, q: Set<String>, fact: String) -> Int {
        let f = concepts(fact)
        let shared = q.intersection(f)
        guard !shared.isEmpty else { return 0 }
        // Only attribute words in common, and the question names a subject the fact never mentions → different subject.
        // (Only known subject words count: car, dog, neighbour, mother… so "Forget my favourite colour" still finds it.)
        if shared.isSubset(of: attributes), !q.subtracting(attributes).subtracting(f).intersection(subjects).isEmpty { return 0 }
        // "neighbour's name" vs "neighbour's dog is called Tiger": the fact is about X's something else.
        let qp = possessives(query), fp = possessives(fact)
        for (owner, asked) in qp where attributes.contains(asked) {
            let factThings = fp.filter { $0.owner == owner }.map(\.thing)
            if !factThings.isEmpty, !factThings.contains(asked),
               factThings.contains(where: { !attributes.contains($0) && !q.contains($0) }) { return 0 }
        }
        // "my dog's name" vs "my neighbour's dog …": same thing, someone else's → rank lower.
        var s = shared.count
        for (owner, thing) in fp where q.contains(thing) && !attributes.contains(thing) && owner != "self" && !q.contains(owner) {
            if qp.contains(where: { $0.thing == thing }) || Text.matches(query, "\\b(my|mera|meri|mere)\\s+\(thing)\\b") { s -= 1 }
        }
        // A single shared word that is someone else's thing is no match at all; otherwise keep it, ranked lower.
        if s <= 0 { return shared.count > 1 ? 1 : 0 }
        return s
    }

    /// "X's Y", "X ka/ki/ke Y", "X का/की/के Y" as (owner, thing) concept pairs.
    static func possessives(_ s: String) -> [(owner: String, thing: String)] {
        func c(_ w: String) -> String { synonyms[w.lowercased()] ?? w.lowercased() }
        var out = [(owner: String, thing: String)]()
        let ns = s.replacingOccurrences(of: "’", with: "'") as NSString
        let patterns = ["([\\p{L}\\p{M}]+)'s\\s+([\\p{L}\\p{M}]+)", "([\\p{L}\\p{M}]+)\\s+(?:ka|ki|ke|का|की|के)\\s+([\\p{L}\\p{M}]+)"]
        for p in patterns {
            guard let re = Text.cache(p) else { continue }
            for m in re.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)) {
                let owner = ns.substring(with: m.range(at: 1)), thing = ns.substring(with: m.range(at: 2))
                out.append((c(owner), c(thing)))
            }
        }
        return out
    }

    /// Distinctive words from saved facts, for the outbound gate (G3).
    public var salientValues: [String] {
        let generic: Set<String> = ["name", "live", "work", "like", "love", "favourite", "have", "with", "from", "years", "old",
                                    "city", "sister", "brother", "mother", "father", "wife", "husband", "friend", "remember",
                                    "today", "tomorrow", "morning", "evening", "going", "want", "need", "also", "very", "really",
                                    // A big city on its own identifies nobody ("bus to Pune" shouldn't ask first); neighbourhoods still do.
                                    "bengaluru", "bangalore", "mumbai", "delhi", "chennai", "hyderabad", "pune", "kolkata", "ahmedabad", "jaipur",
                                    "lucknow", "kochi", "goa", "noida", "gurgaon", "gurugram", "chandigarh", "indore", "bhopal", "agra", "patna",
                                    "surat", "nagpur", "mysuru", "mysore", "coimbatore", "dubai", "london", "singapore", "india", "karnataka",
                                    "maharashtra", "kerala"]
        var out = Set<String>()
        for f in active {
            for w in Text.words(f.text) where w.count >= 4 && !Self.stop.contains(w) && !generic.contains(w) && Self.synonyms[w] == nil {
                out.insert(w)
            }
        }
        return Array(out)
    }
}
