import Foundation

/// One line of the "sent to cloud" log: exactly what left the phone.
public struct CloudLogEntry: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var at = Date()
    public var host: String
    public var body: String            // the full request body, minus the API key header
    public var costINR: Double
    public var latencyMs: Int
    public var ok: Bool
    public var note: String
    public init(host: String, body: String, costINR: Double, latencyMs: Int, ok: Bool, note: String) {
        self.host = host; self.body = body; self.costINR = costINR; self.latencyMs = latencyMs; self.ok = ok; self.note = note
    }
}

public struct CloudAnswer: Sendable {
    public var text: String
    public var costINR: Double
    public var latencyMs: Int
    public var log: [CloudLogEntry]
    public init(text: String, costINR: Double, latencyMs: Int, log: [CloudLogEntry]) {
        self.text = text; self.costINR = costINR; self.latencyMs = latencyMs; self.log = log
    }
}

public protocol CloudService: AnyObject {
    func answer(_ q: CloudQuery, timeout: Double) async throws -> CloudAnswer
}

public enum CloudError: Error { case timeout, http(Int, String), noKey, empty, partial([CloudLogEntry], Double, String) }

extension CloudError {
    /// R5: the live search failed or came back empty while the network was up. We say so; we never let the model guess.
    public var isSearchFailure: Bool {
        if case .partial(_, _, let why) = self { return why.hasPrefix("search") }
        return false
    }
}

/// The single exit: the only code in the app that opens a network connection.
/// Serper for live search (our own code builds the query), Gemini Flash-Lite for the short answer.
public final class GeminiSerperCloud: CloudService {
    private let geminiKey: String
    private let serperKey: String
    private let policy: Policy
    private let session: URLSession

    public init(geminiKey: String, serperKey: String, policy: Policy) {
        self.geminiKey = geminiKey
        self.serperKey = serperKey
        self.policy = policy
        let cfg = URLSessionConfiguration.ephemeral          // no cookies, no cache on disk
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = policy.cloudTimeoutS
        self.session = URLSession(configuration: cfg)
    }

    static let system = "You are a voice assistant. Answer in at most two short spoken sentences, no lists, no markdown. Use the search results when given. If they don't answer it, say you couldn't find it."

    static func langInstruction(_ l: ReplyLang) -> String {
        switch l {
        case .en: return "Reply in English."
        case .hi: return "Reply in Hindi, in Devanagari script."
        case .hinglish: return "Reply in Hinglish: Hindi written in English letters, mixed with English, the way people text in India."
        }
    }

    public func answer(_ q: CloudQuery, timeout: Double) async throws -> CloudAnswer {
        guard !geminiKey.isEmpty else { throw CloudError.noKey }
        let start = Date()
        var logs = [CloudLogEntry]()
        var cost = 0.0
        var context = ""

        if q.needsSearch {
            // R5: a live question with no search behind it would be answered from the model's memory as if live.
            guard !serperKey.isEmpty else { throw CloudError.partial([], 0, "search unavailable: no key") }
            let t0 = Date()
            let body: [String: Any] = ["q": q.query, "gl": "in", "num": 5]
            let data = try JSONSerialization.data(withJSONObject: body)
            var req = URLRequest(url: URL(string: "https://google.serper.dev/search")!, timeoutInterval: timeout)
            req.httpMethod = "POST"
            req.setValue(serperKey, forHTTPHeaderField: "X-API-KEY")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = data
            let (resp, http) = try await session.data(for: req)
            let code = (http as? HTTPURLResponse)?.statusCode ?? -1
            let c = policy.serperUSDPerQuery * policy.usdToINR
            cost += c
            logs.append(CloudLogEntry(host: "google.serper.dev", body: String(data: data, encoding: .utf8) ?? "", costINR: c,
                                      latencyMs: Int(Date().timeIntervalSince(t0) * 1000), ok: code == 200, note: "live search"))
            if code == 200, let js = try? JSONSerialization.jsonObject(with: resp) as? [String: Any] {
                context = Self.snippets(js)
            }
            // No usable results: don't ask Gemini (it would invent a "live" answer). The search stays logged and paid for.
            if context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw CloudError.partial(logs, cost, code == 200 ? "search returned nothing" : "search failed: http \(code)")
            }
        }

        let userText = (context.isEmpty ? "" : "Search results:\n\(context)\n\n") + "Question: \(q.query)\n\(Self.langInstruction(q.replyLang)) At most \(q.maxWords) words."
        let gBody: [String: Any] = [
            "systemInstruction": ["parts": [["text": Self.system]]],
            "contents": [["role": "user", "parts": [["text": userText]]]],
            "generationConfig": ["maxOutputTokens": 160, "temperature": 0.3],
        ]
        let gData = try JSONSerialization.data(withJSONObject: gBody)
        let remaining = max(2.0, timeout - Date().timeIntervalSince(start))   // one deadline for the whole turn
        var greq = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(policy.geminiModel):generateContent")!,
                              timeoutInterval: remaining)
        greq.httpMethod = "POST"
        greq.setValue(geminiKey, forHTTPHeaderField: "x-goog-api-key")
        greq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        greq.httpBody = gData
        let t1 = Date()
        let gResp: Data, gHttp: URLResponse
        do { (gResp, gHttp) = try await session.data(for: greq) }
        catch { if !logs.isEmpty { throw CloudError.partial(logs, cost, "\(error)") } else { throw error } }
        let gCode = (gHttp as? HTTPURLResponse)?.statusCode ?? -1
        var text = ""
        var gCost = 0.0
        if let js = try? JSONSerialization.jsonObject(with: gResp) as? [String: Any] {
            if let cands = js["candidates"] as? [[String: Any]], let content = cands.first?["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                text = parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let u = js["usageMetadata"] as? [String: Any] {
                let inT = Double(u["promptTokenCount"] as? Int ?? 0)
                let outT = Double((u["candidatesTokenCount"] as? Int ?? 0) + (u["thoughtsTokenCount"] as? Int ?? 0))
                gCost = (inT * policy.geminiInputUSDPerM + outT * policy.geminiOutputUSDPerM) / 1_000_000 * policy.usdToINR
            }
        }
        cost += gCost
        logs.append(CloudLogEntry(host: "generativelanguage.googleapis.com", body: String(data: gData, encoding: .utf8) ?? "",
                                  costINR: gCost, latencyMs: Int(Date().timeIntervalSince(t1) * 1000), ok: gCode == 200,
                                  note: policy.geminiModel))
        guard gCode == 200, !text.isEmpty else {
            throw CloudError.partial(logs, cost, gCode == 200 ? "empty answer" : "http \(gCode)")
        }
        text = text.replacingOccurrences(of: "*", with: "")
        return CloudAnswer(text: text, costINR: cost, latencyMs: Int(Date().timeIntervalSince(start) * 1000), log: logs)
    }

    static func snippets(_ js: [String: Any]) -> String {
        var lines = [String]()
        if let ab = js["answerBox"] as? [String: Any] {
            let s = [ab["title"], ab["answer"], ab["snippet"]].compactMap { $0 as? String }.joined(separator: " — ")
            if !s.isEmpty { lines.append("- " + s) }
        }
        if let kg = js["knowledgeGraph"] as? [String: Any], let d = kg["description"] as? String { lines.append("- " + d) }
        for o in (js["organic"] as? [[String: Any]] ?? []).prefix(4) {
            let s = [o["title"], o["snippet"], o["date"]].compactMap { $0 as? String }.joined(separator: " — ")
            lines.append("- " + s)
        }
        return lines.joined(separator: "\n")
    }
}
