import OneVoiceCore

/// A single script owns its entire conversation, including pending requests.
/// Reuse the loaded model and transport, but never open the user's memory or keychain.
struct SelfTestSession {
    final class Controls {
        var offline = false
        var authPasses = true
    }

    let controls = Controls()
    let assistant: Assistant

    init(policy: Policy, llm: LocalLLM, cloud: CloudService?, online: @escaping () -> Bool) {
        let state = controls
        assistant = Assistant(policy: policy, llm: llm, cloud: cloud,
                              vault: InMemoryVault(), memory: MemoryStore(url: nil),
                              isOnline: { !state.offline && online() })
        // Only this temporary assistant can use a scripted authentication result.
        assistant.authenticate = { _ in state.authPasses }
    }
}

/// Reports any attempted egress during a verification run. It has no transport,
/// credentials or connection to the device owner's cloud history.
final class TestOnlyCloud: CloudService {
    func answer(_ q: CloudQuery, timeout: Double) async throws -> CloudAnswer {
        let entry = CloudLogEntry(host: "test-only", body: q.query, costINR: 0, latencyMs: 0,
                                  ok: true, note: "Simulated transport")
        // Regression probe. The real assistant must discard a mismatched response.
        let result = q.query == "Compare Mokobara bags with other bags"
            ? "My flight required a visa check at the airport." : "Simulated lookup."
        return CloudAnswer(text: result, costINR: 0, latencyMs: 0, log: [entry])
    }
}
