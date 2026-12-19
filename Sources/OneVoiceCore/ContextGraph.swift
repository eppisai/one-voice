import Foundation

extension MemoryStore {
    /// Only the answer and the number of supporting statements leave the lookup.
    func groundedContext(_ text: String, lang: ReplyLang) -> FollowUp? {
        guard let result = ContextGraph.lookup(text, in: self) else { return nil }
        switch result {
        case .missing:
            return (L.dontKnow(lang), .memory, "missing saved relationship or attribute")
        case .ambiguous:
            return (L.pick(lang, "Which person do you mean?", "आप किसकी बात कर रहे हैं?",
                "Aap kiski baat kar rahe hain?"), .memory, "ambiguous saved relationship")
        case let .answer(value, ids):
            let reason = ids.count == 1 ? "saved relationship" : "linked \(ids.count) saved facts"
            return (value + (lang == .hi ? "।" : "."), .memory, reason)
        }
    }
}

/// A query-time projection of active facts. No separate store to keep in sync
/// with corrections or deletion. Never add inverse or inferred family links.
enum ContextGraph {
    enum Result: Equatable {
        case answer(String, [UUID])
        case ambiguous, missing
    }

    private struct Key: Hashable {
        let owner: String
        let field: String
    }

    private struct Edge {
        let key: Key
        let value: String
        let id: UUID
    }

    private static let word = #"[\p{L}\p{M}]+"#
    private static let city = "city"
    private static let me = "@me"

    /// Preserve the saved spelling. Unify only explicit possessives and roles.
    private static func normalize(_ source: String) -> String {
        let s = source.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n.?!।"))
        let joined = Text.replace(s, #"(?:['’]s| (?:ka|ki|ke|का|की|के)) +"#, with: "/")
        return Text.replace(joined, #"^(?:my|mera|meri|mere|मेरा|मेरी|मेरे) +"#, with: me + "/")
    }

    private static func role(_ token: String) -> String? {
        guard let r = MemoryStore.synonyms[token.lowercased()],
              r != "boss", MemoryStore.relations.contains(r) else { return nil }
        return r
    }

    private static func edge(_ fact: MemoryFact) -> Edge? {
        guard !fact.text.contains("•"), !fact.text.contains("?"),
              SecretRedactor.keyword(in: fact.text) == nil else { return nil }
        let s = normalize(Text.replace(fact.text, #"^(?:actually|correction|no wait)[,: ]+"#, with: ""))
        let owner = "(" + word + "|" + me + ")"
        let name = "(" + word + ")"
        if let m = Calculator.groups(s, "^" + owner + "/" + name + "(?:/name is| name is| is named| is called| is) " + name + "$")
            ?? Calculator.groups(s, "^" + owner + "/" + name + "/(?:naam|नाम) " + name + " (?:hai|है)$"),
           let field = role(m[1]), !MemoryStore.notNames.contains(m[2].lowercased()),
           !MemoryStore.stop.contains(m[2].lowercased()), role(m[2]) == nil {
            // A bare "is" also precedes adjectives. Require a proper name there.
            if Text.matches(s, "^[^/ ]+/" + word + " is " + word + "$"),
               m[2].first?.isUppercase != true { return nil }
            return Edge(key: Key(owner: m[0].lowercased(), field: field), value: m[2], id: fact.id)
        }
        if let m = residence(s) {
            return Edge(key: Key(owner: m[0].lowercased(), field: city), value: m[1], id: fact.id)
        }
        return nil
    }

    private static func residence(_ s: String) -> [String]? {
        let name = "(" + word + ")"
        return Calculator.groups(s, "^" + name + " (?:lives in|stays in) " + name + "$")
            ?? Calculator.groups(s, "^" + name + " " + name + " (?:mein|में) (?:reht[ai]|raht[ai]|रहता|रहती) (?:hai|है)$")
    }

    private static func query(_ text: String) -> (owner: String, fields: [String])? {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n.?!।"))
        let s = Text.replace(trimmed, #"^(?:uh+|um+)[, ]+"#, with: "")
        // Dictation may omit apostrophes. Repair only a full "my ... name"
        // question with multiple known roles. Never strip an s from a person's name.
        if let m = Calculator.groups(s, #"^what(?: is|['’]?s) +my +((?:[a-z]+['’]?s +){2,4})name(?: +again)?$"#) {
            let words = m[0].split(separator: " ")
            let fields = words.compactMap { role(Text.replace(String($0), #"['’]?s$"#, with: "")) }
            guard fields.count == words.count else { return nil }
            return (me, fields)
        }
        let subject: String
        var residence = false
        if let m = Calculator.groups(s, #"^where does (.+) (?:live|stay)$"#)
            ?? Calculator.groups(s, #"^(.+) (?:kahaan|kahan|कहाँ|कहां) (?:r[ae]ht[ai]|रहती|रहता) (?:hai|hain|है|हैं)$"#) {
            subject = m[0]
            residence = true
        } else if let m = Calculator.groups(s, #"^who is (.+)$"#)
            ?? Calculator.groups(s, #"^what(?: is|['’]s) (.+)['’]s name(?: again)?$"#)
            ?? Calculator.groups(s, #"^(.+) (?:ka naam kya|का नाम क्या|kaun|कौन) (?:hai|hain|है|हैं)$"#) {
            subject = m[0]
        } else { return nil }

        let parts = normalize(subject).lowercased().components(separatedBy: "/")
        let fields = parts.dropFirst().compactMap(role)
        guard fields.count == parts.count - 1, fields.count <= 4,
              !fields.isEmpty || residence, parts[0] == me || Text.matches(parts[0], "^" + word + "$") else { return nil }
        // A single relationship needs an explicit request for the name.
        if parts[0] == me && fields.count == 1 && !residence,
           !Text.matches(s, #" (?:name(?: again)?|ka naam kya hai|का नाम क्या है)$"#) { return nil }
        return (parts[0], fields + (residence ? [city] : []))
    }

    static func lookup(_ text: String, in store: MemoryStore) -> Result? {
        guard text.count <= 180, let q = query(text), SecretRedactor.keyword(in: text) == nil,
              !Router.isLive(text) else { return nil }
        let edges = store.active.compactMap(edge)
        let introductions = edges.filter { $0.key.field != city }
        var owner = q.owner
        var proof = [UUID]()
        for (index, field) in q.fields.enumerated() {
            let aliases = introductions.filter { $0.value.lowercased() == owner }
            if Set(aliases.map(\.key)).count > 1 { return .ambiguous }
            // Direct residence statements are already supported by ordinary recall.
            if q.fields == [city] { return nil }
            let matches = edges.filter { $0.key == Key(owner: owner, field: field) }
            guard let hit = matches.first else {
                if q.owner == me && q.fields.count == 1 { return nil }
                if q.owner == me, q.fields.count == 2, q.fields.last == city {
                    // "My sister lives in ..." can coexist with a separate introduction.
                    if index == 0 || store.active.contains(where: {
                        let s = normalize($0.text)
                        guard s.hasPrefix(me + "/"), let m = residence(String(s.dropFirst(me.count + 1))) else { return false }
                        return role(m[0]) == q.fields[0]
                    }) { return nil }
                }
                if index == 0 && owner != me && aliases.isEmpty && !store.personNames.contains(owner) { return nil }
                return .missing
            }
            guard Set(matches.map { $0.value.lowercased() }).count == 1 else { return .ambiguous }
            proof.append(hit.id)
            if index == q.fields.count - 1 { return .answer(hit.value, proof) }
            owner = hit.value.lowercased()
        }
        return nil
    }
}
