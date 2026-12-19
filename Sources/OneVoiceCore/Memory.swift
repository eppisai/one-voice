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
            for m in Text.all(f.text, "(?:sister|brother|mother|father|wife|husband|son|daughter|friend|boss|colleague|neighbour|neighbor|cousin|behen|bhai|beti|beta|dost|saheli|padosi|padosan)\\s+([A-Z][a-z]{2,})") {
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

    static let explicit = "\\b(remember|note (this|that|down)|save (this|that)|yaad rakh(na|o|iye)?|note kar( lo|o)?|dhyan rakh(na)?)\\b|याद रख|नोट कर|रिमेंबर|रिमेम्बर"
    static let question = "\\?|\\b(tell me|give me|explain|batao|bataiye|bata do|sunao|suna do|samjhao)\\b|बताओ|बताइए|सुनाओ|समझाओ|^\\s*(what|who|where|when|which|how|why|do you|did i|can you|is|are|kya|kaun|kahan|kab|kaise|kitna|kitne|kyun)\\b|\\b(kya|kaun|kahan|kab|kaise|kitna|kitne|kis|kisko|kiska|kiski|kiske)\\b|किस|क्या|कौन|कहाँ|कहां|कब|कैसे|कितना|कितने"
    static let firstPersonFact = "^\\s*(my|i am|i'm|im|i live|i work|i have|i like|i love|i prefer|i was born|i study|i stay|i take|i usually|i always|i normally|i go|i eat|i drink|i use|i wear|i need|i was|i got|i drive|i own|i speak|i play|i walk|i sleep|i wake|i visit|i teach|i don't eat|i do not eat|i don't drink|i can't eat|actually my|actually i|no,? my|mera|meri|mere|main|mai|mujhe|maine|actually mera|actually meri)\\b|^\\s*(मेरा|मेरी|मेरे|मैं|मुझे|मैंने)"
    /// Habits said mid-sentence: "Every night I take…", "roz main dawai leta hoon", "रोज़ मैं दवा लेती हूँ".
    static let habitFact = "\\bi (take|usually|always|normally|eat|drink|wear|go to|use)\\b|\\b(main|mai|mein)\\b.*\\b(leta|leti|lete|jata|jati|jaata|jaati|khata|khati|khaata|khaati|peeta|peeti|pita|piti|rehta|rehti|rahta|rahti|karta|karti|pehenta|pehenti|pehnta|pehnti|chalata|chalati|uthta|uthti|sota|soti)\\s+(hoon|hun|hu|hoo|hu+n)\\b|मैं.*(लेता|लेती|जाता|जाती|खाता|खाती|पीता|पीती|रहता|रहती|करता|करती|पहनता|पहनती|चलाता|चलाती|उठता|उठती|सोता|सोती)\\s*(हूँ|हूं|हू)|\\b(mujhe|muje)\\b.*\\b(allergy|allergic|elarji)\\b|मुझे.*(एलर्जी|ऐलर्जी)"
    /// "I need to know…", "I want…", "can you…": a request, not a fact about the user.
    static let request = "^\\s*i (need|want|would like|wanna) (to (know|find|check|ask|see|get|book|call|send|buy|order|learn|understand|search|make|write|cook)|you|help|some help|a recipe|information|info|directions)\\b|\\b(i was wondering|i wonder|can you|could you|would you|will you|please tell|help me|tell me)\\b|^\\s*i (go|use|need|got|was)\\s*$|\\b(check|search|dhoondh|dhundh|google|look up)\\s*(karo|kar do|kijiye|kariye|karna|kar ke|online|it)?\\b.*$|\\b(online|internet)\\b"
    static let correction = "\\b(actually|sorry|no wait|correction|galat|nahi nahi|asal mein)\\b|असल में|गलत"

    public static func shouldSave(_ text: String) -> Bool {
        if Text.matches(text, explicit) { return true }
        let t = Text.replace(text, "^\\s*(hi|hello|hey|ok|okay|so|namaste|हाय|नमस्ते)[,!. ]+", with: "").trimmingCharacters(in: .whitespaces)
        guard Text.matches(t, firstPersonFact) || Text.matches(t, habitFact), !Text.matches(t, question), !Text.matches(t, request) else { return false }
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
        "मुझे", "muje", "remind", "yaad", "dilao", "anything", "something", "kuch", "कुछ", "हैं", "कौन", "कहाँ", "कहां",
        "कब", "कैसे", "कितना", "कितने", "कितनी", "kitni", "kaunsa", "kaunsi", "konsa", "konsi", "कौनसा", "कौनसी", "कौन सा",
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
