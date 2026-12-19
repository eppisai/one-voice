import Foundation

/// What the user wants this turn, decided by the phone's model from the conversation (not by keyword rules).
/// Privacy stays deterministic and runs before this: secrets never reach it (the vault path handles them).
public struct TurnFrame: Sendable, Equatable {
    public enum Intent: String, Sendable { case save, recall, correction, question, live, chat, action }
    public var intent: Intent
    public var facts: [String]      // save / correction: each fact as one short sentence
    public var query: String        // live: a standalone web search query; question: the cleaned question
}

public enum Understanding {
    static let grammar = #"""
    root ::= "{\"intent\": \"" intent "\", \"facts\": [" factlist "], \"query\": \"" chars "\"}"
    intent ::= "save" | "recall" | "correction" | "question" | "live" | "chat" | "action"
    factlist ::= (fact (", " fact)*)?
    fact ::= "\"" chars "\""
    chars ::= [^"\\\n]*
    """#

    static let system = """
    You read what a user just said to a voice assistant on their phone and decide what they want. They may speak English, Hindi or Hinglish, and the speech recogniser may have misheard some words: use the conversation to understand them.
    Intents:
    - save: the user tells you facts about themselves or their people (family, health, home, work, plans), one or many. Put each fact in "facts" as one short sentence, in their own language. Take facts ONLY from the Latest message, never from the conversation. Each fact must name who it is about ("My mother has…", "Ishita's mother's name is…"), never start with he, she, they, woh or unka. A request to remember something ("take this as a fact", "yaad rakhna") is a save.
    - correction: the user changes something they said earlier ("actually…", "no, it's…"). Put the corrected fact in "facts" as a full sentence (say who it is about).
    - recall: the user asks about something about themselves or their people (what they told you, their family, their health, their plans).
    - live: answering needs current information from the internet: news, weather, scores, prices, products or brands to buy, travel options or timings, what is open, anything "right now", or the user asks you to check or search online. Put ONE standalone English web search query in "query", using the conversation to resolve words like it, that, then, there.
    - question: general knowledge, how-to or advice you can answer yourself. Put the question in "query".
    - chat: greetings and small talk.
    - action: they ask you to call, message, pay, book or set an alarm or reminder.
    Output only the JSON.
    """

    static let examples: [(String, String)] = [
        ("Save these facts: my uncle has asthma and I am 31 years old.",
         #"{"intent": "save", "facts": ["My uncle has asthma.", "I am 31 years old."], "query": ""}"#),
        ("Meri nani ka naam Kamla hai aur unko knee pain hai.",
         #"{"intent": "save", "facts": ["Meri nani ka naam Kamla hai.", "Meri nani ko knee pain hai."], "query": ""}"#),
        ("What's happening with Barcelona?",
         #"{"intent": "live", "facts": [], "query": "FC Barcelona latest news"}"#),
        ("Which bag should I buy, Mokobara or some other brand?",
         #"{"intent": "live", "facts": [], "query": "Mokobara bags vs other brands comparison"}"#),
        ("What does my nani have?", #"{"intent": "recall", "facts": [], "query": ""}"#),
        ("Why didn't you check online then?",
         #"{"intent": "live", "facts": [], "query": "(the earlier question, as a standalone search)"}"#),
        ("Who wrote Gitanjali?", #"{"intent": "question", "facts": [], "query": "Who wrote Gitanjali?"}"#),
        ("Set an alarm for 6 am.", #"{"intent": "action", "facts": [], "query": ""}"#),
    ]

    /// `conversation`: recent turns, masked (secrets as •). Vault and camera turns are left out by the caller.
    static func prompt(conversation: [(String, String)], text: String) -> String {
        var s = Prompts.turn("system", system)
        for (u, a) in examples { s += Prompts.turn("user", "Conversation: (none)\nLatest: " + u) + Prompts.turn("model", a) }
        let convo = conversation.isEmpty ? "(none)" : conversation.map { "User: \($0.0)\nAssistant: \($0.1)" }.joined(separator: "\n")
        return s + Prompts.turn("user", "Conversation:\n\(convo)\nLatest: \(text)") + "<|turn>model\n"
    }

    static func parse(_ out: String) -> TurnFrame? {
        guard let d = out.data(using: .utf8), let js = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let i = (js["intent"] as? String).flatMap(TurnFrame.Intent.init(rawValue:)) else { return nil }
        let facts = (js["facts"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 && !$0.contains("[") && !$0.lowercased().contains("not specified") }
        var query = (js["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if query.hasPrefix("(") { query = "" }      // the example's placeholder, never a real query
        return TurnFrame(intent: i, facts: facts, query: query)
    }

    /// One isolated, grammar-locked call on the phone's model. nil if the model fails (the caller keeps its old path).
    public static func understand(_ text: String, conversation: [(String, String)], llm: LocalLLM) async -> TurnFrame? {
        let out = (try? await llm.complete(prompt: prompt(conversation: conversation, text: text), maxTokens: 160, grammar: grammar)) ?? ""
        return parse(out)
    }
}
