import Foundation

/// Cloud transcription for one unsure clip. Used only when the phone's own transcript is unsure (low confidence)
/// and neither on-device transcript shows a secret cue (a PIN/OTP/password word, a number, a saved secret), so a
/// missed PIN never leaves as raw audio. Every call is listed in the Cloud log with its cost.
public struct CloudTranscriber: Sendable {
    let geminiKey: String
    let model: String
    let inputUSDPerM: Double
    let outputUSDPerM: Double
    let usdToINR: Double

    public init(geminiKey: String, policy: Policy) {
        self.geminiKey = geminiKey
        model = policy.geminiModel
        inputUSDPerM = policy.geminiInputUSDPerM
        outputUSDPerM = policy.geminiOutputUSDPerM
        usdToINR = policy.usdToINR
    }

    /// True only when BOTH on-device recognisers produced a transcript, neither holds a secret cue (a PIN/OTP/password
    /// word, a number, a saved secret), and the user has explicitly consented to audio uploads. An empty transcript means
    /// the phone could not check the audio, so it never leaves. Raw audio upload is off by default (`cloudTranscription`).
    public static func safeToSend(en: String, hi: String, vaultValues: [String], userConsented: Bool) -> Bool {
        guard userConsented else { return false }
        let e = en.trimmingCharacters(in: .whitespacesAndNewlines), h = hi.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !e.isEmpty, !h.isEmpty else { return false }
        // A secret word in either script, or any run of 3+ digits (as digits or number words, after normalising), keeps
        // the clip on the phone. Short codes like "L2" or "4G" are not secrets and don't block it.
        for t in [e, h] {
            if SecretRedactor.keyword(in: t) != nil { return false }
            if Text.matches(t, "\\b(pin|otp|password|passcode|cvv|code|pen|bin)\\b|पिन|पासवर्ड|ओटीपी|पेन") { return false }
            if NumberNormalizer.digitRuns(NumberNormalizer.normalize(t, secretContext: true)).contains(where: { $0.count >= 3 }) { return false }
        }
        let all = (en + " " + hi).lowercased()
        return !vaultValues.contains { $0.count >= 3 && all.contains($0.lowercased()) }
    }

    /// `wav`: 16 kHz mono 16-bit WAV. Returns nil on any failure (the caller keeps the phone's transcript).
    public func transcribe(wav: Data, timeout: Double) async -> (text: String, entry: CloudLogEntry, costINR: Double)? {
        guard !geminiKey.isEmpty,
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else { return nil }
        let prompt = "Transcribe this short voice message to a voice assistant exactly as spoken. It may be English, Hindi or Hinglish. "
            + "Write everything in Latin letters (Hindi words as Hinglish, for example: accha, kya, mausam). "
            + "Spell brand, product and place names correctly (for example Mokobara, Bengaluru). Output only the transcript."
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt], ["inline_data": ["mime_type": "audio/wav", "data": wav.base64EncodedString()]]]]],
            "generationConfig": ["maxOutputTokens": 120, "temperature": 0],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue(geminiKey, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let t0 = Date()
        guard let (resp, http) = try? await URLSession.shared.data(for: req) else { return nil }
        let code = (http as? HTTPURLResponse)?.statusCode ?? -1
        var text = "", cost = 0.0
        if let js = try? JSONSerialization.jsonObject(with: resp) as? [String: Any] {
            if let c = (js["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any],
               let parts = c["parts"] as? [[String: Any]] {
                text = parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let u = js["usageMetadata"] as? [String: Any] {
                let inT = Double(u["promptTokenCount"] as? Int ?? 0), outT = Double(u["candidatesTokenCount"] as? Int ?? 0)
                cost = (inT * inputUSDPerM + outT * outputUSDPerM) / 1_000_000 * usdToINR
            }
        }
        let secs = Double(max(0, wav.count - 44)) / 32000
        let entry = CloudLogEntry(host: "generativelanguage.googleapis.com",
                                  body: String(format: "{\"transcribe\": \"%.1f s of audio, no secret cue on the phone\"}", secs),
                                  costINR: cost, latencyMs: Int(Date().timeIntervalSince(t0) * 1000), ok: code == 200,
                                  note: "cloud transcription · \(model)")
        return (code == 200 ? text : "", entry, cost)
    }
}
