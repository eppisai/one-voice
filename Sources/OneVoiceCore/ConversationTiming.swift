import Foundation

/// Durations are monotonic. A new instance is used after each spoken reply.
public struct ConversationTiming {
    public enum Decision: Equatable { case listen, submit, end }
    private let started: TimeInterval
    private var lastSpeech: TimeInterval?
    private var quietSince: TimeInterval?
    public var hasHeardSpeech: Bool { lastSpeech != nil }

    public init(now: TimeInterval) { started = now }

    public mutating func heardSpeech(now: TimeInterval) {
        lastSpeech = now
    }

    public func recording(now: TimeInterval) -> Decision {
        guard let lastSpeech else { return now - started >= 9 ? .end : .listen }
        return now - lastSpeech >= 1.6 || now - started >= 45 ? .submit : .listen
    }

    /// Require quiet after the last queued chunk, including short gaps between sentences.
    public mutating func readyToListen(now: TimeInterval, speaking: Bool) -> Bool {
        if speaking { quietSince = nil; return false }
        if quietSince == nil { quietSince = now }
        return now - (quietSince ?? now) >= 0.65
    }

    public static func isStop(_ text: String) -> Bool {
        let phrase = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        return ["stop", "stop listening", "end conversation", "end the conversation", "stop conversation",
                "bas karo", "sunna band karo", "बस करो", "सुनना बंद करो", "बात बंद करो"].contains(phrase)
    }
}
