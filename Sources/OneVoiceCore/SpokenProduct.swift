import Foundation

/// Recover a *proposal* from messy speech, never a tool call. Only public
/// catalogue tokens can appear in the proposal, even when the user also
/// described their address, usage, work or family. Approval is separate.
struct SpokenProduct {
    let brand: String
    let category: String
    let uncertain: Bool

    var question: String { "Compare \(brand) \(category) with other \(category)" }

    private static let brands = ["American Tourister", "Samsonite", "Wildcraft", "Mokobara",
                                 "Skybags", "Aristocrat", "Assembly", "Safari", "Delsey"]
    private static let bagTypes = ["bag", "bags", "backpack", "backpacks", "luggage", "suitcase", "suitcases", "rucksack"]

    private static func key(_ word: String) -> String {
        var result = ""
        for c in word.lowercased() where c.isLetter && result.last != c { result.append(c) }
        return result
    }

    static func proposal(_ text: String) -> Self? {
        guard text.count <= 600, !OutboundGate.namesSecret(text), !OutboundGate.containsIdentityRequest(text) else { return nil }
        let words = Text.words(text.replacingOccurrences(of: "’", with: "'"))
        let terms = Set(words)
        guard !terms.isDisjoint(with: bagTypes),
              terms.isDisjoint(with: ["no","not","never","don't","dont","stop","cancel","ignore","forget","save","remember","order","pay","send","nahi","mat","नहीं","मत"]),
              !Text.matches(text, #"\b(?:where is|who has|who owns|whose|lost|stolen|left my|find my|my (?:friend|sister|brother|daughter|wife|husband|son)|passport|bank|medical|medication)\b"#)
        else { return nil }
        let fragment = words.count <= 5 && !terms.contains("my")
        guard fragment || !terms.isDisjoint(with: ["compare","compared","comparison","vs","versus","recommend","buy","choose","buying","alternatives","better","cheaper"]) else { return nil }

        // Look immediately beside a product noun. Joining adjacent tokens
        // handles a named entity split into two or three words by dictation.
        var matches = [String: Int]()
        for i in words.indices where bagTypes.contains(words[i]) {
            for count in 1...3 where count <= i {
                let slice = words[(i-count)..<i]
                guard slice.allSatisfy({ $0.count >= 2 && $0.allSatisfy(\.isLetter) }) else { continue }
                let candidate = key(slice.joined())
                guard (5...20).contains(candidate.count) else { continue }
                for name in brands {
                    let target = key(name)
                    // A recognizer can drop the start of a long name. Only
                    // accept a unique suffix in an explicit purchase request.
                    if !fragment, target.count >= 8, target.count - candidate.count == 3,
                       target.hasSuffix(candidate) {
                        matches[name] = min(matches[name] ?? Int.max, 3)
                        continue
                    }
                    let limit = target.count >= 8 ? 2 : 1
                    guard abs(target.count - candidate.count) <= limit else { continue }
                    let distance = Text.editDistance(candidate, target)
                    guard distance <= limit, candidate.prefix(3) == target.prefix(3) || candidate.suffix(4) == target.suffix(4) else { continue }
                    matches[name] = min(matches[name] ?? Int.max, distance)
                }
            }
        }
        guard matches.count == 1, let (brand, distance) = matches.first else { return nil }
        let normalized = words.joined(separator: " ")
        guard !brands.contains(where: { $0 != brand && normalized.contains($0.lowercased()) }) else { return nil }
        guard distance > 0 || !ShoppingIntent.isComparison(text) else { return nil }
        let category: String
        if !terms.isDisjoint(with: ["backpack","backpacks","rucksack"]) { category = "backpacks" }
        else if terms.contains("cabin") { category = "cabin bags" }
        else if !terms.isDisjoint(with: ["suitcase","suitcases"]) { category = "suitcases" }
        else { category = "bags" }
        return Self(brand: brand, category: category, uncertain: distance > 0)
    }
}
