import Foundation

extension MemoryStore {
    typealias FollowUp = (text: String, route: RouteKind, reason: String)

    /// Only answer when one saved statement supplies both the subject and
    /// requested attribute. Keep the original wording, especially for numbers.
    func followUp(_ text: String, previousUser: String?, lang: ReplyLang) -> FollowUp? {
        guard !active.isEmpty, !text.contains("•"), !Text.matches(text, Self.request),
              !Router.isLive(text) else { return nil }
        let query = MemoryPhrase(text)
        guard query.words.count <= 24, let field = query.field else { return nil }
        let asking = Text.matches(text, Self.question)
        let editing = !asking && Text.matches(text, Self.correction)
        guard asking || editing else { return nil }
        let clarify: FollowUp = (L.pick(lang, "Which saved detail do you mean?",
            "आप किस जानकारी की बात कर रहे हैं?", "Aap kis baat ki baat kar rahe hain?"),
            .memory, "unclear correction or subject")
        let pronoun = !query.tokens.isDisjoint(with: ["she","he","woh","wo","वह","वो"])
        // A single relationship can point to a fact saved under that person's
        // name. Only accept a direct introduction with one name and one role.
        var selectors = query.selectors
        if editing, field == .time, query.tokens.isDisjoint(with: MemoryPhrase.events), let previousUser {
            let previous = MemoryPhrase(previousUser)
            if previous.field == .time && previous.tokens.isDisjoint(with: MemoryPhrase.events) { return clarify }
        }
        if asking, field == .birthday, selectors.count == 1, let role = selectors.first,
           Self.relations.contains(role) {
            let introductions = active.filter {
                Self.concepts($0.text).intersection(Self.relations) == [role]
                    && Text.matches($0.text, Self.namePattern)
                    && Self.possessives($0.text).allSatisfy { !Self.relations.contains($0.thing) }
            }
            if introductions.count == 1 {
                let names = Set(Text.words(introductions[0].text)).intersection(personNames)
                if names.count == 1 { selectors = names }
            }
        }
        let matches = active.filter { fact in
            let saved = MemoryPhrase(fact.text)
            guard saved.field == field else { return false }
            if editing, field == .residence || field == .age, query.isSelfOnly {
                return saved.isSelfOnly
            }
            if editing && pronoun && field == .residence {
                guard let previousUser,
                      selectors.isSubset(of: ["she", "he", "woh", "wo", "वह", "वो", "has", "just"]) else { return false }
                if query.tokens.contains("she"), !saved.tokens.isDisjoint(with: ["brother","father","husband","son"]) { return false }
                if query.tokens.contains("he"), !saved.tokens.isDisjoint(with: ["sister","mother","wife","daughter"]) { return false }
                return Text.words(Self.stripDiscourse(previousUser)) == saved.words &&
                    !saved.tokens.isDisjoint(with: Self.relations)
            }
            if field == .time {
                guard !saved.tokens.isDisjoint(with: MemoryPhrase.events) else { return false }
                let events = query.tokens.intersection(MemoryPhrase.events)
                guard query.selectors.subtracting(["baje","बजे","o'clock","galti","gayi","mistake","time","at"]).isSubset(of: saved.tokens) else { return false }
                return events.isEmpty ? editing : events.isSubset(of: saved.tokens)
            }
            let names = asking && field == .residence ? selectors.union([query.value].compactMap { $0 }) : selectors
            guard !names.isEmpty, names.allSatisfy({ saved.contains($0) }) else { return false }
            // An existence question about a place alone isn't about the user.
            return !names.isDisjoint(with: Self.relations) || !names.isDisjoint(with: saved.subject)
                || names.contains(where: { name in saved.subject.contains { MemoryPhrase.sameName(name, $0) } })
        }
        guard matches.count == 1, let fact = matches.first else {
            return editing || matches.count > 1 ? clarify : nil
        }
        if editing {
            let old = MemoryPhrase(fact.text)
            guard let source = query.valueRange, let range = old.valueRange,
                  !query.negatesValue, !old.negatesValue,
                  old.tokens.isDisjoint(with: ["and", "aur", "और"]),
                  query.tokens.isDisjoint(with: ["and", "aur", "और", "maybe", "perhaps", "shayad", "शायद"])
            else { return clarify }
            let value = String(text[source])
            let updated = fact.text.replacingCharacters(in: range, with: value)
            replaceFact(fact, with: updated)
            let acknowledgement = L.updated(lang) + " " + L.trimEnd(updated) + (lang == .hi ? "।" : ".")
            return (acknowledgement, .memorySave, "corrected one saved detail")
        }
        var quote = fact.text
        if field == .residence && fact.text.contains(" and ") {
            // A fact can introduce two friends. Read only the matching clause.
            let parts = fact.text.components(separatedBy: " and ").filter {
                let clause = MemoryPhrase($0)
                return clause.field == .residence && selectors.allSatisfy(clause.contains)
                    && (query.value.map(clause.contains) ?? true)
            }
            guard parts.count == 1 else { return clarify }
            quote = parts[0]
        }
        let intro = L.pick(lang, "You told me", "आपने बताया था", "Aapne bataya tha")
        return (intro + ", “" + L.trimEnd(quote) + ".”", .memory, "exact saved detail")
    }
}

private struct MemoryPhrase {
    enum Field { case time, age, birth, residence, birthday }
    static let events: Set<String> = ["meeting","flight","appointment","अपॉइंटमेंट"]
    private static let clock: Set<String> = ["baje","बजे","o'clock"]
    private static let years: Set<String> = ["years","saal","साल"]
    private static let birth: Set<String> = ["born","birth","paida","जन्म","पैदा"]
    private static let residence: Set<String> = ["live","moved","shift","शिफ्ट"]
    let raw: String
    let words: [String]
    let tokens: Set<String>
    let field: Field?
    let value: String?

    init(_ text: String) {
        raw = text
        let w = Text.words(text)
        words = w
        let t = Set(w.map { MemoryStore.synonyms[$0] ?? $0 })
        tokens = t
        var slot: String?
        if t.contains("birthday") {
            field = .birthday
        } else if !t.isDisjoint(with: Self.birth) {
            field = .birth
        } else if !t.isDisjoint(with: Self.years) && t.isDisjoint(with: ["ago","pehle","पहले"]) {
            field = .age
            slot = Self.before(w, Self.years)
        } else if !t.isDisjoint(with: Self.clock) {
            field = .time
            slot = Self.before(w, Self.clock)
        } else if !t.isDisjoint(with: Self.residence),
                  !t.contains("moved") || Text.matches(text, #"\bmoved\s+(?:to|in|from)\b"#) {
            field = .residence
            if let i = w.lastIndex(where: { ["in","to"].contains($0) }), i + 1 < w.count {
                slot = w[i + 1]
            } else {
                slot = Self.before(w, ["mein","में","shift","शिफ्ट"])
            }
        } else {
            field = nil
        }
        if field == .age || field == .time {
            if let s = slot, let n = Int(NumberNormalizer.normalize(s, secretContext: false)),
               (0...(field == .age ? 125 : 23)).contains(n) {
                value = s
            } else { value = nil }
        } else { value = slot }
    }

    private static func before(_ words: [String], _ markers: Set<String>) -> String? {
        guard let i = words.lastIndex(where: markers.contains), i > 0 else { return nil }
        return words[i - 1]
    }

    // Replace a single complete token, never the same letters inside another word.
    var valueRange: Range<String.Index>? {
        guard let value, words.filter({ $0 == value }).count == 1 else { return nil }
        if field == .residence {
            guard !isNumber(value), value.allSatisfy(\.isLetter) else { return nil }
            // An English place can span several words. Never replace only its first word.
            if let i = words.lastIndex(where: { ["in","to"].contains($0) }), i + 2 != words.count { return nil }
        }
        let spans = raw.split { $0.isWhitespace || $0.isPunctuation || $0 == "।" }
        guard let span = spans.first(where: { $0.lowercased() == value }) else { return nil }
        return span.startIndex..<span.endIndex
    }

    var isSelfOnly: Bool {
        selectors.isEmpty && !tokens.isDisjoint(with: ["i","i'm","main","mai","मैं"])
    }

    var negatesValue: Bool {
        // "Nahi nahi, Mina nine saal ki hai, eight nahi" denies eight, not nine.
        let negatives: Set<String> = ["nahi","nahin","नहीं","नही","not","never","isn't","doesn't"]
        for (index, word) in words.enumerated() where negatives.contains(word) {
            if index < 2, words.starts(with: ["nahi","nahi"]) { continue }
            if index > 0, isNumber(words[index - 1]), words[index - 1] != value { continue }
            return true
        }
        return false
    }

    var selectors: Set<String> {
        tokens.subtracting(MemoryStore.stop)
            .subtracting(Self.birth).subtracting(Self.years).subtracting(Self.residence)
            .subtracting(["birthday","kab","जी","ji","now","ab","अब","किस","kis","kitne","कितने","कितनी","hui","hua","हुआ","हुई",
                          "old","actually","sorry","असल","नहीं","nahi","kahan","kahaan","gayi","gaya","ho","से"])
            .filter { !isNumber($0) && $0 != value }
    }

    private func isNumber(_ word: String) -> Bool {
        Int(NumberNormalizer.normalize(word, secretContext: false)) != nil
    }

    var subject: Set<String> {
        var set = tokens.subtracting(MemoryStore.stop)
        if let value { set.remove(value) }
        return set
    }

    func contains(_ selector: String) -> Bool {
        tokens.contains(selector) || tokens.contains { Self.sameName(selector, $0) }
    }

    static func sameName(_ a: String, _ b: String) -> Bool {
        guard Text.hasDevanagari(a) != Text.hasDevanagari(b) else { return false }
        let hindi = Text.hasDevanagari(a) ? a : b
        let latin = Text.hasDevanagari(a) ? b : a
        let rendered = Assistant.latinize(hindi)
        guard latin.count >= 3 else { return false }
        if rendered == latin { return true }
        // Minor vowel variation between scripts. Never fuzzy-match two Latin names.
        guard latin.count >= 5, Text.editDistance(latin, rendered) == 1 else { return false }
        return latin.filter { !"aeiou".contains($0) } == rendered.filter { !"aeiou".contains($0) }
    }
}
