import Foundation
import SwiftUI
import AVFoundation
import OneVoiceCore

struct ChatLine: Identifiable {
    let id = UUID()
    var user: String
    var reply: String
    var route: RouteKind
    var reason: String
    var ms: Int
    var firstWordMs: Int?
    var costINR: Double
}

enum InputLang: String, CaseIterable, Identifiable {
    case auto = "EN / Hinglish"
    case hindi = "हिंदी"
    var id: String { rawValue }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var lines: [ChatLine] = []
    @Published var status = "Loading Gemma on the phone…"
    @Published var ready = false
    @Published var listening = false
    @Published var thinking = false
    @Published var partial = ""
    @Published var online = true
    @Published var totalCost = 0.0
    @Published var cloudLog: [CloudLogEntry] = []
    @Published var inputLang: InputLang = .auto
    @Published var lastRoute: RouteKind?
    @Published var revealText: String?
    var forcedOffline = false          // only the self-test uses this; demos use real airplane mode

    let speech = SpeechInput()
    let speaker = Speaker()
    let net = NetworkWatch()
    let vault = KeychainVault()
    let engine = LlamaEngine()
    var whisper: AnyObject?            // set when the Whisper model is present (Hindi)
    var dictation: AnyObject?          // Apple's on-device Hindi dictation (iOS 26), once its model is installed
    var assistant: Assistant!
    var policy: Policy
    private var pressStart = Date()
    private var replyStart = Date()
    private var firstWordAt: Date?

    static var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    init() {
        policy = AppModel.loadPolicy()
        let memURL = AppModel.docs.appendingPathComponent("memory.json")
        let gemini = Bundle.main.object(forInfoDictionaryKey: "OVGeminiKey") as? String ?? ""
        let serper = Bundle.main.object(forInfoDictionaryKey: "OVSerperKey") as? String ?? ""
        let cloud = GeminiSerperCloud(geminiKey: gemini, serperKey: serper, policy: policy)
        assistant = Assistant(policy: policy, llm: engine, cloud: cloud, vault: vault, memory: MemoryStore(url: memURL),
                              isOnline: { [weak net] in net?.online ?? false })
        assistant.isOnline = { [weak self] in guard let self else { return false }; return !self.forcedOffline && self.net.online }
        assistant.headsetConnected = { AudioRoute.headset }
        assistant.onCloudStart = { [weak self] lang in
            DispatchQueue.main.async { self?.speaker.say(L.checking(lang)) }
        }
        online = net.online
        net.onChange = { [weak self] ok in
            guard let self else { return }
            self.online = ok
            self.log(["event": "network", "online": ok])
            // Back online: answer the live question that was asked while offline, out loud, in the same voice.
            if ok { Task { @MainActor in
                if let r = await self.assistant.networkCameBack() { self.speaker.say(r.text); self.record(r) }
            } }
        }
        speaker.onStartSpeaking = { [weak self] in
            DispatchQueue.main.async { if self?.firstWordAt == nil { self?.firstWordAt = Date() } }
        }
        speech.onPartial = { [weak self] t in DispatchQueue.main.async { self?.partial = t } }
    }

    static func loadPolicy() -> Policy {
        let override = docs.appendingPathComponent("policy.json")
        if FileManager.default.fileExists(atPath: override.path) { return Policy.load(from: override) }
        return Policy.load(from: Bundle.main.url(forResource: "policy", withExtension: "json"))
    }

    func reloadPolicy() {
        policy = AppModel.loadPolicy()
        assistant.policy = policy
        status = "Policy reloaded: budget ₹\(policy.cloudBudgetINR), secret window \(policy.secretWindowTurns) turns"
        log(["event": "policy_reloaded"])
    }

    func start() async {
        for f in ["probe.jsonl", "llama.log"] { try? FileManager.default.removeItem(at: AppModel.docs.appendingPathComponent(f)) }
        AudioRoute.configure()
        _ = await SpeechInput.requestPermissions()
        let path = AppModel.docs.appendingPathComponent("gemma4-e2b.gguf").path
        guard FileManager.default.fileExists(atPath: path) else { status = "Model file missing: copy gemma4-e2b.gguf into Documents"; return }
        let t0 = Date()
        let eng = engine
        do {
            try await Task.detached { try eng.load(path: path, gpu: true) }.value
            _ = try? await engine.complete(prompt: "<|turn>user\nhi<turn|>\n<|turn>model\n", maxTokens: 1, onToken: nil)
            ready = true
            let secs = Date().timeIntervalSince(t0)
            status = String(format: "Ready · Gemma 4 E2B on this phone · %.1fs · voice %@", secs, speaker.voiceName)
            log(["event": "model_loaded", "secs": secs, "english_on_device": speech.onDeviceEnglish, "voice": speaker.voiceName,
                 "route": AudioRoute.describe])
        } catch {
            status = "Model failed: \(error.localizedDescription)"
        }
        await prepareDictation()
        if dictation == nil { await loadWhisperIfPresent() }   // Whisper only if Apple's Hindi dictation is unavailable
        await runSelfTestIfRequested()
    }

    /// If Documents/autotest.json exists (copied from the Mac), run its steps as typed turns and log every result.
    func runSelfTestIfRequested() async {
        let url = AppModel.docs.appendingPathComponent("autotest.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let steps = obj["steps"] as? [[String: Any]] else { return }
        try? FileManager.default.removeItem(at: url)
        let speak = obj["speak"] as? Bool ?? false
        if obj["fresh"] as? Bool ?? false { clearAll() }
        log(["event": "selftest_start", "name": obj["name"] as? String ?? "", "steps": steps.count])
        for step in steps {
            if let n = step["network"] as? String { forcedOffline = (n == "off"); log(["event": "selftest_network", "value": n]); continue }
            let t0 = Date()
            let r: Reply
            if let c = step["camera"] as? String { r = await assistant.handleCamera(ocrText: c) }
            else if let wav = step["wav"] as? String {
                var heard = ""
                if #available(iOS 26.0, *), let d = dictation as? HindiDictation, let buf = HindiDictation.readFile(AppModel.docs.appendingPathComponent(wav)) {
                    let t0 = Date()
                    let text = (try? await d.transcribe([buf])) ?? ""
                    log(["event": "dictation_file", "file": wav, "ms": Int(Date().timeIntervalSince(t0) * 1000), "text": text, "debug": d.lastDebug])
                    heard = text
                }
                if heard.isEmpty { heard = await whisperTranscribeFile(wav) ?? "" }
                r = await assistant.handle(heard, langHint: Text.hasDevanagari(heard) ? .hi : nil)
            }
            else { r = await assistant.handle(step["say"] as? String ?? "") }
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            if speak { speaker.say(r.text) }
            lines.append(ChatLine(user: r.userDisplay, reply: r.display, route: r.route, reason: r.reason, ms: ms, firstWordMs: nil, costINR: r.costINR))
            totalCost = assistant.totalCostINR; cloudLog = assistant.cloudLog; lastRoute = r.route
            log(["event": "selftest_turn", "id": step["id"] as? String ?? "", "route": r.route.rawValue, "reason": r.reason,
                 "ms": ms, "cost_inr": r.costINR, "user": r.userDisplay, "reply": r.display])
        }
        forcedOffline = false
        log(["event": "selftest_done", "total_cost_inr": assistant.totalCostINR, "cloud_calls": assistant.cloudLog.count,
             "cloud_bodies": assistant.cloudLog.map { $0.body }])
    }

    // MARK: Talking

    func pressMic() {
        guard ready, !listening else { return }
        speaker.stop()
        partial = ""
        pressStart = Date()
        do {
            try speech.start(useApple: inputLang == .auto)
            listening = true
        } catch {
            status = "Mic error: \(error.localizedDescription)"
        }
    }

    func releaseMic() {
        guard listening else { return }
        listening = false
        Task {
            let (appleText, samples) = await speech.stop()
            var text = appleText
            var hint: ReplyLang? = nil
            if inputLang == .hindi || appleText.isEmpty {
                if let w = await transcribeHindiBuffers(speech.lastBuffers, samples: samples) { text = w; hint = Text.hasDevanagari(w) ? .hi : nil }
            }
            partial = ""
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { status = "Didn't catch that. Hold the button while you speak."; return }
            await ask(text, hint: hint)
        }
    }

    func ask(_ text: String, hint: ReplyLang? = nil) async {
        thinking = true
        replyStart = Date()
        firstWordAt = nil
        var streamed = false
        let r = await assistant.handle(text, langHint: hint) { [weak self] tok in
            streamed = true
            DispatchQueue.main.async { self?.speaker.feed(tok) }
        }
        if streamed && r.spokeEarly { speaker.flush() } else { speaker.say(r.text) }
        record(r)
        thinking = false
    }

    func look(_ image: UIImage) {
        Task {
            thinking = true
            replyStart = Date()
            firstWordAt = nil
            let text = await OCR.read(image)
            let lang: ReplyLang = inputLang == .hindi ? .hi : .en
            let r = await assistant.handleCamera(ocrText: text, lang: lang)
            speaker.say(r.text)
            record(r)
            thinking = false
        }
    }

    func record(_ r: Reply) {
        let ms = Int(Date().timeIntervalSince(replyStart) * 1000)
        if r.route == .vault, r.display != r.text { revealText = r.display }
        lines.append(ChatLine(user: r.userDisplay, reply: r.display, route: r.route, reason: r.reason, ms: ms, firstWordMs: nil, costINR: r.costINR))
        lastRoute = r.route
        totalCost = assistant.totalCostINR
        cloudLog = assistant.cloudLog
        let lineID = lines.last?.id
        // First-word time is known once speech starts; fill it in shortly after.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, let id = lineID, let i = self.lines.firstIndex(where: { $0.id == id }), let fw = self.firstWordAt else { return }
            self.lines[i].firstWordMs = Int(fw.timeIntervalSince(self.replyStart) * 1000)
            self.log(["event": "turn", "route": r.route.rawValue, "reason": r.reason, "lang": r.lang.rawValue, "ms": ms,
                      "first_word_ms": self.lines[i].firstWordMs ?? -1, "cost_inr": r.costINR, "online": self.online,
                      "user": r.userDisplay, "reply": r.display, "audio": AudioRoute.describe])
        }
    }

    func resetChat() {
        assistant.resetConversation()
        lines = []; totalCost = 0; cloudLog = []; lastRoute = nil
        log(["event": "reset_chat"])
    }

    func clearAll() {
        resetChat()
        assistant.memory.clear()
        vault.clear()
        log(["event": "cleared_memory_and_vault"])
    }

    // MARK: Hindi (Whisper)

    func loadWhisperIfPresent() async {
        #if canImport(WhisperKit)
        await loadWhisper()
        #endif
    }

    func prepareDictation() async {
        guard #available(iOS 26.0, *) else { return }
        let d = HindiDictation()
        let t0 = Date()
        let st = await d.prepare()
        log(["event": "dictation_prepare", "status": st, "secs": Date().timeIntervalSince(t0)])
        if d.ready { dictation = d }
    }

    /// Apple's Hindi dictation first (fast, on device); Whisper if it isn't available.
    func transcribeHindiBuffers(_ buffers: [AVAudioPCMBuffer], samples: [Float]) async -> String? {
        if #available(iOS 26.0, *), let d = dictation as? HindiDictation, !buffers.isEmpty {
            let t0 = Date()
            if let text = try? await d.transcribe(buffers), !text.isEmpty {
                log(["event": "dictation_heard", "ms": Int(Date().timeIntervalSince(t0) * 1000)])
                return text
            }
        }
        return await transcribeHindi(samples)
    }

    func transcribeHindi(_ samples: [Float]) async -> String? {
        #if canImport(WhisperKit)
        return await whisperTranscribe(samples)
        #else
        return nil
        #endif
    }

    // MARK: Log the phone writes, so results can be read from the Mac.

    func log(_ obj: [String: Any]) {
        var o = obj
        o["t"] = ISO8601DateFormatter().string(from: Date())
        guard let d = try? JSONSerialization.data(withJSONObject: o), var line = String(data: d, encoding: .utf8) else { return }
        line += "\n"
        let url = AppModel.docs.appendingPathComponent("onevoice-log.jsonl")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }
}
