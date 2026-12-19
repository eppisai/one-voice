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
    public var cloudTimeoutS = 6.0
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
    public var historyTurns = 4

    public init() {}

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
