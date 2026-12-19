import Foundation

/// One pending question, shown to the user verbatim. The assistant consumes the
/// offer on the very next turn. A different payload or a late answer cannot use it.
struct CloudOffer {
    let question: CloudQuery
    let created: TimeInterval
    let secretContext: Bool

    init(_ question: CloudQuery, secretContext: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.question = question
        self.secretContext = secretContext
        created = now
    }

    func permits(_ q: CloudQuery, reply: String, now: TimeInterval) -> Bool {
        guard (0...120).contains(now - created), Text.isYes(reply, for: .send) else { return false }
        return q.requestID == question.requestID && q.query == question.query
            && q.needsSearch == question.needsSearch && q.replyLang == question.replyLang
            && q.maxWords == question.maxWords && q.v == question.v
    }
}

/// Mandatory check at the assistant's only cloud call site. No model output can
/// confer permission. All reasons are fixed codes suitable for a redacted trace.
enum CloudPermission {
    enum Verdict: Equatable { case permit(String), deny(String) }

    static func check(_ q: CloudQuery, approval: (CloudOffer, String)? = nil,
                      vault: [String], memory: [String], secretContext: Bool,
                      policy: Policy, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Verdict {
        guard !q.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .deny("empty") }
        let approved = approval.map { $0.0.permits(q, reply: $0.1, now: now) } ?? false
        if approval != nil && !approved { return .deny("invalid_approval") }
        let decision = OutboundGate.check(q, vaultValues: vault, memoryValues: memory,
            secretWindowOpen: secretContext, turnUsedPrivateContext: false, policy: policy)
        switch decision {
        case .block(let rule, _): return .deny(rule)
        case .confirm(let rule, _, _): return approved ? .permit("consent_" + rule) : .deny(rule)
        case .allow:
            if approved { return .permit("consent") }
            if q.needsSearch { return .permit("live") }
            return policy.autoEscalate ? .permit("policy") : .deny("needs_approval")
        }
    }
}
