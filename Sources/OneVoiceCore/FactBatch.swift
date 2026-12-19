import Foundation

/// A proposed batch only. Never resolve an unclear subject or copy a free-form clause.
struct FactBatch {
    let facts: [String]
    let needsRepeat: Bool

    static func parse(_ text: String) -> FactBatch? {
        let line = Text.replace(text.replacingOccurrences(of: "’", with: "'"), #"[ \t]+"#, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cue = #"^(?:please )?(?:save|remember|note down|store) (?:these|the following|all these|these following|my family) (?:family )?(?:facts|details|points)(?: about (?:me and my family|my family|my parents|me))?(?=[\s:,.!;—-]|$)"#
        guard Text.matches(line, cue) else { return nil }
        let retry = FactBatch(facts: [], needsRepeat: true)
        guard line.count <= 1200, !OutboundGate.namesSecret(line), !OutboundGate.containsIdentityRequest(line),
              !Text.matches(line, #"\b(?:passport|aadhaar|pan card|password|account|pin|otp|cvv|code|ignore|forget|delete|cancel|don't|do not|instead|actually|correction|send|call|order|pay|search|upload)\b|[•?]"#) else { return retry }

        let body = Text.replace(line, cue + #"[\s:,.!;—-]*"#, with: "")
        let parts = Text.replace(body, #"(?:[.!;,\n]+|\band\b)+"#, with: "\n")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty, parts.count <= 16 else { return retry }
        let relation = "(mother|mom|mum|father|dad|wife|husband)"
        var seen = [String: String](), order = [String](), conflicts = Set<String>()
        var repeatNeeded = false
        for part in parts {
            let s = part.lowercased()
            let height = Calculator.groups(s, #"^my (?:\#(relation)'s )?height is ([1-9][0-9]{1,2}) (?:cm|centimet(?:er|re)s?)$"#)
            let age = Calculator.groups(s, #"^(?:i am|i'm|my \#(relation) is) ([1-9][0-9]{0,2}) years? old$"#)
            guard let fields = height ?? age, let digits = fields.last, let n = Int(digits),
                  height != nil ? (40...250).contains(n) : (1...120).contains(n) else {
                repeatNeeded = true
                continue
            }
            var who = fields.count == 2 ? fields[0] : ""
            if who == "mom" || who == "mum" { who = "mother" }
            if who == "dad" { who = "father" }
            let key = who + (height == nil ? ":age" : ":height")
            let fact = height != nil
                ? (who.isEmpty ? "My" : "My \(who)'s") + " height is \(n) cm"
                : (who.isEmpty ? "I am" : "My \(who) is") + " \(n) year\(n == 1 ? "" : "s") old"
            if let existing = seen[key] {
                if existing != fact { conflicts.insert(key) }
            } else {
                seen[key] = fact
                order.append(key)
            }
        }
        let facts = order.filter { !conflicts.contains($0) }.compactMap { seen[$0] }
        return FactBatch(facts: facts, needsRepeat: repeatNeeded || !conflicts.isEmpty || facts.isEmpty)
    }
}
