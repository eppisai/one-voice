import Foundation

/// Identifies requests to compare consumer goods. This never authorizes a
/// lookup. Check private names, credentials and permission at the caller.
public enum ShoppingIntent {
    private static let categories: [String: String] = {
        let groups = [
            "bag bags backpack backpacks rucksack rucksacks luggage suitcase suitcases trolley trolleys handbag handbags duffel duffle बैग बैग्स बैकपैक सूटकेस ट्रॉली लगेज",
            "wallet wallets", "phone phones smartphone smartphones mobile iphone iphones मोबाइल फ़ोन फोन",
            "laptop laptops macbook लैपटॉप", "tablet tablets", "monitor monitors", "camera cameras कैमरा",
            "headphone headphones earphones headset हेडफोन", "earbud earbuds ईयरबड्स",
            "speaker speakers", "watch watches smartwatch smartwatches घड़ी", "charger chargers",
            "glasses sunglasses frames eyeglasses चश्मा चश्मे", "shoe shoes sneakers जूते",
            "jacket jackets", "tv tvs टीवी", "fridge refrigerator फ्रिज", "vacuum vacuums",
            "mixer mixers", "fan fans", "printer printers", "bicycle bicycles bike bikes साइकिल"
        ]
        var result = [String: String]()
        for group in groups {
            let words = Text.words(group)
            for word in words { result[word] = words.first }
        }
        return result
    }()
    private static let excluded: Set<String> = [
        "my", "mine", "our", "his", "her", "their", "daughter", "son", "friend", "sister", "brother", "husband",
        "wife", "boss", "mother", "father", "dad", "mom", "meri", "mera", "mere", "behen", "bhai", "beti", "dost",
        "मेरा", "मेरे", "मेरी", "दोस्त", "बहन", "भाई", "बेटी", "बेटा", "माँ", "पत्नी", "पति",
        "loans", "loan", "emi", "mortgage", "debt", "insurance", "invest", "investment", "investments",
        "shares", "stock", "stocks", "funds", "crypto", "medicine", "prescription", "medication", "treatment",
        "लोन", "कर्ज", "निवेश", "बीमा", "दवा", "दवाई", "passport", "aadhaar", "password", "pin", "otp",
        "did", "bought", "purchased", "brought", "book", "pay", "order", "send", "cancel", "मत", "nahi", "mat", "don't", "dont"
    ]
    private static let comparisons: Set<String> = [
        "compare", "comparison", "versus", "vs", "better", "best", "cheaper", "alternatives", "alternative",
        "recommend", "suggest", "recommendations", "difference", "differences", "behtar", "accha", "achha",
        "tulna", "mukabala", "तुलना", "बेहतर", "अच्छा", "अच्छे", "सुझाओ", "बढ़िया", "फर्क", "अंतर", "बेस्ट"
    ]
    private static let purchase: Set<String> = [
        "buy", "get", "choose", "pick", "purchase", "kharidu", "kharidun", "kharidoon", "kharidna", "loon",
        "lu", "lun", "lena", "lene", "le", "खरीदूँ", "खरीदूं", "खरीदना", "लूँ", "लूं", "लेना", "चुनूँ", "चुनूं"
    ]

    public static func productCategory(_ text: String) -> String? {
        Text.words(text).compactMap { categories[$0] }.last
    }

    public static func hasProduct(_ text: String) -> Bool {
        productCategory(text) != nil
    }

    public static func isComparison(_ text: String) -> Bool {
        let words = Set(Text.words(text.replacingOccurrences(of: "’", with: "'")))
        guard hasProduct(text), words.isDisjoint(with: excluded),
              !Router.isPersonal(text), !OutboundGate.namesSecret(text),
              !Text.matches(text, #"\b(?:how (?:to|can|do|should)|what should i do|advice|settings|repair|kaise)\b|कैसे|सलाह"#),
              !Text.matches(text, #"(?<!what)['’]s\s"#),
              text.range(of: #"\bfor\s+[A-Z][a-z]+(?:\s+[A-Z][a-z]+)?[?.!]*$"#, options: .regularExpression) == nil
        else { return false }
        if !words.isDisjoint(with: ["explain", "focuses", "mechanism", "science", "समझाओ"]),
           words.isDisjoint(with: purchase.union(["price", "recommend", "cheaper", "budget"])) { return false }
        if !words.isDisjoint(with: comparisons) { return true }
        let seeking = !words.isDisjoint(with: [
            "which", "what", "should", "kaunsa", "kaunsi", "kaun", "konsa", "konsi", "kon", "kya",
            "कौन", "कौनसा", "कौनसी", "क्या", "चाहिए"
        ])
        return seeking && !words.isDisjoint(with: purchase)
    }

    /// Retain only named products and explicit constraints from a checked public
    /// request. Never copy a previous turn or search result into a new request.
    struct BagComparison {
        let brand: String
        let other: String?
        let qualifier: String

        func question(for answer: String) -> String? {
            let category: String
            let choice = Text.replace(answer.lowercased(), #"^\s*(?:a |the |please )?|(?:,? please)?[.!?।]*\s*$"#, with: "")
            switch choice {
            case "backpack", "backpacks", "back pack", "बैकपैक": category = "backpacks"
            case "cabin", "cabin bag", "cabin bags", "केबिन बैग": category = "cabin bags"
            case "check-in suitcase", "check in suitcase", "checked suitcase", "चेक-इन सूटकेस": category = "check-in suitcases"
            default: return nil
            }
            return "Compare \(brand) \(category) with \(other ?? "other") \(category)\(qualifier)"
        }
    }

    /// Only accept a complete, supported comparison. Unknown constraints or
    /// additional brands must not disappear when narrowing the product type.
    static func bagComparison(_ query: String) -> BagComparison? {
        guard productCategory(query) == "bag", isComparison(query) else { return nil }
        let suffix = #"(?:\s+(?:under|below|up to)\s+(?:₹\s*|INR\s*)?\d[\d,]*(?:\s+rupees)?)?(?:\s+in India)?$"#
        let text = Text.replace(query, #"[,.!?]+\s*$"#, with: "")
        let qualifier = Text.all(text, suffix).first ?? ""
        let stem = String(text.dropLast(qualifier.count))
        let product = #"(?:bags?|luggage|backpacks?|cabin bags?|check[ -]in suitcases?)"#
        let named = #"([a-z]{3,30})"#
        let direct = #"^(?:compare |which |should i buy )?"# + named + #"\s+"# + product
            + #"(?:\s+(?:with|vs|versus|or|and)\s+(?:other bags?|other backpacks?|other cabin bags?|other check-in suitcases?|similar alternatives|([a-z]{3,30})(?:\s+bags?)?))?$"#
        let paired = #"^(?:compare )?"# + named + #"\s+(?:vs|versus|or|and)\s+"# + named + #"\s+bags?$"#
        let spoken = #"^(?:(?:i['’]m|i am) thinking of buying (?:a )?bags?[, ]+)?(?:tell me[, ]+)?which (?:bag|one|match) should i (?:buy|choose|pick)[, ]+"#
            + named + #"\s+or\s+(?:(?:some )?other(?: bag)?|something else|([a-z]{3,30}))$"#
        guard let names = Calculator.groups(stem, direct) ?? Calculator.groups(stem, paired) ?? Calculator.groups(stem, spoken),
              let first = names.first else { return nil }
        let generic = Set(Text.words("the which what should other similar some new travel best good cheap waterproof durable affordable budget office school cabin buying looking different another brand any better"))
        guard names.allSatisfy({ !generic.contains($0.lowercased()) && !hasProduct($0) && !purchase.contains($0.lowercased()) && !comparisons.contains($0.lowercased()) }) else { return nil }
        return BagComparison(brand: first, other: names.dropFirst().first, qualifier: qualifier)
    }

    /// A proposed clarification for a conflicting bag-brand transcription.
    /// Show this exact question and wait for approval before using it.
    public static func suggestedQuestion(_ text: String) -> String? {
        guard isComparison(text) else { return nil }
        let words = Text.words(text)
        let paired = zip(words, words.dropFirst())
        let brands = paired.compactMap { word, next in next == "bag" || next == "bags" ? word : nil }
        guard brands.count == 3, Set(brands) == ["mobar", "mogo", "other"],
              words.contains("which"), words.contains("buy"),
              words.contains("with"), !words.contains("mokobara") else { return nil }
        return "Compare Mokobara bags with other bags."
    }
}

extension ShoppingIntent {
    static func personalAdvice(_ text: String) -> Bool {
        let w = Set(Text.words(text))
        guard hasProduct(text), !isComparison(text), !OutboundGate.containsIdentityRequest(text),
              !w.isDisjoint(with: ["my","me","mera","meri","mere","mujhe","मेरे","मेरी","मेरा","मुझे"]),
              w.isDisjoint(with: ["compare","comparison","compared","brands","brand","price","prices","online","today","cost","current","did","bought","order","stock","send","forget","remember","save","replace","repair","medicine","medical","prescription","loan","emi","search","live","pay","never","don't","not","मत","नहीं","nahi"]),
              !Text.matches(text, #"\b(?:under|below|versus|vs|password|previously|used to|prescribed)\b|[₹$•<>]|\d"#)
        else { return false }
        return Text.matches(text, #"\b(?:should i (?:buy|get|choose|pick)|what (?:kind|type) of .+ (?:for|would)|which .+ (?:for|to buy)|(?:kaunsa|kaunsi|konsa|konsi) .+ (?:lu|loon|kharidu|lena))\b|(?:कैसा|कैसी|कौन सा|कौन सी).+(?:खरीदूँ|खरीदूं|लूँ|लूं)"#)
    }

    static let adviceGrammar = #"""
root ::= "{\"pick\":\"" phrase "\",\"why\":\"" phrase "\"}"
phrase ::= [^"\\\n\r]+
"""#
    static func advicePrompt(_ text: String, _ lang: ReplyLang) -> String {
        let system = #"Give practical shopping advice only for the needs stated. Pick ONE product type or feature. If alternatives are given, choose between those. Explain why it fits this use. No specific brands, prices, specifications or web claims. Return only JSON {"pick":"one short recommendation", "why":"one short reason"}."#
        let language = L.pick(lang, "Reply in English.", "Reply in Hindi written in Devanagari.", "Reply in Hinglish using Roman letters.")
        return Prompts.turn("system", system + "\n" + language) + Prompts.turn("user", text) + "<|turn>model\n"
    }

    static func readAdvice(_ raw: String) -> String? {
        guard let parsed = try? JSONDecoder().decode([String:String].self, from: Data(raw.utf8)),
              parsed.count == 2, let pick = parsed["pick"], let why = parsed["why"] else { return nil }
        let parts = [pick, why].map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
        let text = parts.joined(separator: ". ") + "."
        guard parts.allSatisfy({ !$0.isEmpty }), Text.words(text).count <= 44, !OutboundGate.namesSecret(text),
              !Assistant.looksLikeInstruction(text), !Text.matches(text, #"\d|[₹$<>]|\b(?:sent|paid|ordered|booked|searched|verified|googled|price|online|http|www)\b"#) else { return nil }
        return text
    }
}
