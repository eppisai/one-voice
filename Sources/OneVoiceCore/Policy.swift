import Foundation

/// Every threshold the PM may change live. Loaded from `policy.json`; missing keys keep these defaults.
public struct Policy: Codable, Sendable {
    // Privacy
    public var secretWindowTurns = 2          // turns after "PIN"/"OTP" in which any digits are secret
    public var maxDigitRun = 2                // longer digit runs in a cloud query need a check
    public var maxQueryChars = 160
    public var modelSecretCheck = true        // isolated on-phone model double-check for secrets (adds protection only)
    public var memoryMatchAction = "confirm"  // a saved personal value in a cloud query: "confirm" | "block"
    // Routing
    public var complexMinWords = 14           // long "explain / compare / why" questions may use the cloud
    public var cloudForComplex = true
    public var selfCheckRoute = false       // off: regressed the Mac suites (19 Dec); the on-phone answer starts with [answer]/[escalate]; escalate → cloud model or queue
    public var understand = false             // the phone's model decides intent (save/recall/live/question…) from the conversation; rules only for privacy, sums, consent
    public var llmFirst = false               // one model: Gemma holds the conversation; rules only for privacy, camera and sums
    public var autoEscalate = false           // D1: off. The phone offers "Want me to check online?" and sends the exact line only on yes
    public var cloudTranscription = false     // OFF by default: raw audio upload needs the user's explicit consent (and both transcripts checked, no secret cue)
    public var cloudTranscriptionBelow = 0.6  // en-IN confidence under this counts as unsure
    public var homeCity = "Bengaluru"         // a setting, not a memory fact: weather/AQI/rain questions that name no place search for this city
    public var cloudTimeoutS = 9.0           // search ≈3 s + answer ≈1–2 s on venue networks; 6 s timed out on the phone
    // Cost
    public var cloudBudgetINR = 0.80          // per conversation
    public var maxTurnCostINR = 0.30
    public var usdToINR = 92.42
    public var geminiInputUSDPerM = 0.30      // Gemini 3.5 Flash-Lite list price, 19 Dec 2026
    public var geminiOutputUSDPerM = 2.50
    public var serperUSDPerQuery = 0.001      // Serper list price per search
    public var geminiModel = "gemini-3.5-flash-lite"
    // Replies
    public var maxReplyTokens = 90
    public var memoryTopK = 5
    public var historyTurns = 4               // used only when fullHistory is false
    public var fullHistory = true             // on: Mac suites +4 −1 (19 Dec); whole conversation (minus vault and camera turns) up to historyTokenBudget
    public var historyTokenBudget = 3000
    public var stablePrompt = false           // off: regressed memory answers (19 Dec); one system prompt for every route; per-turn rules go in the user message

    public init() {}

    /// This policy with some keys replaced (the phone self-test runs a suite on the old and new paths).
    public func merged(with obj: [String: Any]) -> Policy {
        guard var base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] else { return self }
        for (k, v) in obj { base[k] = v }
        guard let data = try? JSONSerialization.data(withJSONObject: base), let p = try? JSONDecoder().decode(Policy.self, from: data) else { return self }
        return p
    }

    public static func load(from url: URL?) -> Policy {
        guard let url, let data = try? Data(contentsOf: url) else { return Policy() }
        // Merge: decode onto defaults key by key.
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Policy())) as? [String: Any]
        else { return Policy() }
        for (k, v) in obj { base[k] = v }
        guard let merged = try? JSONSerialization.data(withJSONObject: base),
              let p = try? JSONDecoder().decode(Policy.self, from: merged) else { return Policy() }
        return p
    }
}
