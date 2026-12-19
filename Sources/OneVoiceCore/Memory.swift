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

    public func clear() { facts = []; persist() }

    public func forget(_ ids: [UUID]) {
        for i in facts.indices where ids.contains(facts[i].id) { facts[i].superseded = true }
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
        return active.last { f in
            Text.matches(f.text, Self.namePattern) && !Self.concepts(f.text).intersection(rel).isEmpty
                && Self.concepts(f.text) != Self.concepts(text)
        }
    }

    /// People's names the user told us, so they can be stripped from any cloud query.
    public var personNames: [String] {
        var out = Set<String>()
        for f in active {
            for m in Text.all(f.text, "(?:name is|named|called|naam hai|naam|नाम है|नाम)\\s+([A-Za-z\\u0900-\\u097F]{2,})") {
                if let last = m.split(separator: " ").last { out.insert(String(last).lowercased()) }
            }
            for m in Text.all(f.text, "(?:sister|brother|mother|father|wife|husband|son|daughter|friend|boss|behen|bhai|beti|beta)\\s+([A-Z][a-z]{2,})") {
                if let last = m.split(separator: " ").last { out.insert(String(last).lowercased()) }
            }
        }
        out.subtract(["is", "hai", "my", "the", "and"])
        return Array(out)
    }

    private func persist() {
        guard let url, let data = try? JSONEncoder().encode(facts) else { return }
        try? data.write(to: url, options: [.atomic])
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true      // never copied to iCloud backup
        try? u.setResourceValues(values)
    }

    // MARK: Saving

    static let explicit = "\\b(remember|note (this|that|down)|save (this|that)|yaad rakh(na|o|iye)?|note kar( lo|o)?|dhyan rakh(na)?)\\b|याद रख|नोट कर|रिमेंबर|रिमेम्बर"
    static let question = "\\?|\\b(tell me|give me|explain|batao|bataiye|bata do|sunao|suna do|samjhao)\\b|बताओ|बताइए|सुनाओ|समझाओ|^\\s*(what|who|where|when|which|how|why|do you|did i|can you|is|are|kya|kaun|kahan|kab|kaise|kitna|kitne|kyun)\\b|\\b(kya|kaun|kahan|kab|kaise|kitna|kitne)\\b|क्या|कौन|कहाँ|कहां|कब|कैसे|कितना|कितने"
    static let firstPersonFact = "^\\s*(my|i am|i'm|i live|i work|i have|i like|i love|i prefer|i was born|i study|i stay|actually my|actually i|no,? my|mera|meri|mere|main|mai|mujhe|maine|actually mera|actually meri)\\b|^\\s*(मेरा|मेरी|मेरे|मैं|मुझे)"
    static let correction = "\\b(actually|sorry|no wait|correction|galat|nahi nahi|asal mein)\\b|असल में|गलत"

    public static func shouldSave(_ text: String) -> Bool {
        if Text.matches(text, explicit) { return true }
        let t = Text.replace(text, "^\\s*(hi|hello|hey|ok|okay|so|namaste|हाय|नमस्ते)[,!. ]+", with: "").trimmingCharacters(in: .whitespaces)
        guard Text.matches(t, firstPersonFact), !Text.matches(t, question) else { return false }
        // Needs a verb of being/having, so "my head hurts" style chatter still saves but bare "my" fragments don't.
        return t.split(separator: " ").count >= 3
    }

    /// Saves the fact; if it corrects an earlier one, marks that one superseded and returns it.
    @discardableResult
    public func add(_ text: String, lang: ReplyLang) -> MemoryFact? {
        var replaced: MemoryFact?
        let clean = Text.replace(text, "^[\\s,.]*(hi|hello|hey|namaste)?[,!. ]*(please |ok |okay )?(remember( that)?|yaad rakh(na|o)?( ki)?|note (this|that)( down)?:?)\\s*", with: "")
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

    // MARK: Recall

    static let stop: Set<String> = [
        "what", "whats", "is", "are", "was", "the", "a", "an", "my", "me", "i", "you", "your", "do", "did", "does", "of", "to",
        "in", "on", "and", "or", "tell", "please", "can", "know", "about", "it", "that", "this", "remember", "s",
        "kya", "hai", "hain", "mera", "meri", "mere", "ka", "ki", "ke", "ko", "mein", "batao", "bata", "tha", "thi",
        "maine", "mujhe", "aap", "tum", "se", "bhi", "toh", "who", "where", "when", "which", "how", "tumhe", "pata",
        "क्या", "है", "मेरा", "मेरी", "मेरे", "का", "की", "के", "को", "में", "बताओ", "था", "थी", "मैंने",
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
        "called": "name", "naam": "name", "नाम": "name", "name": "name",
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

    public func recall(_ query: String, k: Int) -> [MemoryFact] {
        let pool = active
        if Text.matches(query, Self.recapQuestion) { return Array(pool.suffix(k)) }
        let q = Self.concepts(query)
        guard !q.isEmpty else { return [] }
        let scored = pool.enumerated().map { (i, f) in (f, Self.overlap(q, Self.concepts(f.text)), i) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 > $1.2 }
        return Array(scored.prefix(k).map(\.0))
    }

    /// Distinctive words from saved facts, for the outbound gate (G3).
    public var salientValues: [String] {
        let generic: Set<String> = ["name", "live", "work", "like", "love", "favourite", "have", "with", "from", "years", "old",
                                    "city", "sister", "brother", "mother", "father", "wife", "husband", "friend", "remember",
                                    "today", "tomorrow", "morning", "evening", "going", "want", "need", "also", "very", "really"]
        var out = Set<String>()
        for f in active {
            for w in Text.words(f.text) where w.count >= 4 && !Self.stop.contains(w) && !generic.contains(w) && Self.synonyms[w] == nil {
                out.insert(w)
            }
        }
        return Array(out)
    }
}
