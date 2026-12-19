import Foundation
import SwiftUI
import AVFoundation
import Combine
import LocalAuthentication
import OneVoiceCore

/// A saved secret shown on screen after Face ID (R1): never spoken, hidden again after 10 s.
struct RevealedSecret: Identifiable, Equatable {
    let id = UUID()
    let label: String
    let value: String
}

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
    @Published var revealed: RevealedSecret?
    private var revealHide: Task<Void, Never>?
    private var selfTestAuthPasses = true   // a self-test step {"auth": "fail"} makes the skipped Face ID check fail
    @Published var lastGlassesFrame: UIImage?     // the last picture the glasses took, shown for the judges
    @Published var looking = false
    var forcedOffline = false
    var selfTestRunning = false        // mutes the spoken "let me check online" filler during automated runs          // only the self-test uses this; demos use real airplane mode

    let speech = SpeechInput()
    let speaker = Speaker()
    let net = NetworkWatch()
    let vault = KeychainVault()
    let engine = LlamaEngine()
    let glasses = Glasses()
    let wake = WakeWord()                   // "Hey One Voice", optional, off by default (Wake.swift)
    let pocket = PocketMode()               // screen off when covered, app stays in front (Wake.swift)
    private var glassesWatch: AnyCancellable?
    private var watches = Set<AnyCancellable>()
    private var handsFree = false           // listening started by a glasses tap (no button held)
    private var heardAt = Date()
    private var heardText = ""
    private var silenceTask: Task<Void, Never>?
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
        assistant.authenticate = { [weak self] reason in await self?.verifyOwner(reason) ?? false }
        assistant.onEvent = { [weak self] e in DispatchQueue.main.async { self?.log(e) } }
        assistant.onCloudStart = { [weak self] lang in
            DispatchQueue.main.async { if self?.selfTestRunning == false { self?.speaker.say(L.checking(lang)) } }
        }
        online = net.online
        net.onChange = { [weak self] ok in
            guard let self else { return }
            self.online = ok
            self.log(["event": "network", "online": ok])
            // Back online: answer the live question that was asked while offline, out loud, in the same voice.
            if ok { Task { @MainActor in
                var waited = 0
                while (self.thinking || self.listening || self.speaker.isBusy) && waited < 60 { try? await Task.sleep(nanoseconds: 300_000_000); waited += 1 }
                if let r = await self.assistant.networkCameBack() { self.speaker.say(r.text); self.record(r) }
            } }
        }
        speaker.onStartSpeaking = { [weak self] in
            DispatchQueue.main.async { if self?.firstWordAt == nil { self?.firstWordAt = Date() } }
        }
        speaker.onLog = { [weak self] rec in DispatchQueue.main.async { self?.log(rec) } }   // voice used + time to first audio, per utterance
        speech.onPartial = { [weak self] t in DispatchQueue.main.async { self?.partialChanged(t) } }
        speech.onRouteChangeWhileRecording = { [weak self] in
            DispatchQueue.main.async { self?.log(["event": "audio_route_changed_while_recording"]); self?.releaseMic() }
        }
        glassesWatch = glasses.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        glasses.onLog = { [weak self] o in self?.log(o) }
        glasses.onTalkTap = { [weak self] in self?.glassesTalkTap() }
        glasses.onCaptureButton = { [weak self] in self?.lookThroughGlasses() }
        speaker.onWillSpeak = { [weak self] in self?.wake.pause("speaking") }
        wake.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &watches)
        pocket.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &watches)
        wake.attach(self)
        pocket.attach(glasses: glasses) { [weak self] o in self?.log(o) }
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
        glasses.start()                    // connects in the background; the phone works without it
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
                 "route": AudioRoute.describe, "glasses": glasses.summary])
        } catch {
            status = "Model failed: \(error.localizedDescription)"
        }
        log(["event": "ocr_languages", "languages": OCR.supportedLanguages])
        await prepareDictation()
        if dictation == nil { await loadWhisperIfPresent() }   // Whisper only if Apple's Hindi dictation is unavailable
        log(["event": "selftest_check", "exists": FileManager.default.fileExists(atPath: AppModel.docs.appendingPathComponent("autotest.json").path)])
        await runSelfTestIfRequested()
    }

    /// If Documents/autotest.json exists (copied from the Mac), run it and log every result.
    /// Supports {"suites": [script, ...]}: each script runs with fresh memory and vault, and is scored on the phone.
    func runSelfTestIfRequested() async {
        let url = AppModel.docs.appendingPathComponent("autotest.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { log(["event": "selftest_error", "step": "read", "error": "\(error)"]); return }
        let parsed: Any
        do { parsed = try JSONSerialization.jsonObject(with: data) } catch { log(["event": "selftest_error", "step": "parse", "error": "\(error)"]); return }
        guard let obj = parsed as? [String: Any] else { log(["event": "selftest_error", "step": "shape"]); return }
        try? FileManager.default.removeItem(at: url)
        let suites = (obj["suites"] as? [[String: Any]]) ?? [obj]
        log(["event": "selftest_start", "suites": suites.count])
        selfTestRunning = true
        defer { selfTestRunning = false }
        var board = [[String: Any]]()
        for suite in suites {
            clearAll()
            forcedOffline = false
            let name = suite["name"] as? String ?? ""
            let savedPolicy = assistant.policy
            if let over = suite["policy"] as? [String: Any] { assistant.policy = savedPolicy.merged(with: over) }
            defer { assistant.policy = savedPolicy }
            let privateValues = (suite["privateValues"] as? [String] ?? []).map { $0.lowercased() }
            var pass = 0, fail = 0
            var fails = [String]()
            var sev: [String: [Int]] = ["blocker": [0, 0], "major": [0, 0], "minor": [0, 0]]
            selfTestAuthPasses = true
            for step in suite["steps"] as? [[String: Any]] ?? [] {
                if let a = step["auth"] as? String { selfTestAuthPasses = (a != "fail"); continue }
                let expected = ReplyExpectation(routes: step["expectRoute"] as? [String],
                                                required: step["mustContain"] as? [String],
                                                forbidden: step["mustNotContain"] as? [String])
                let t0 = Date()
                let r: Reply?
                if let n = step["network"] as? String {
                    forcedOffline = (n == "off")
                    r = n == "on" ? await assistant.networkCameBack() : nil
                    if let back = r {
                        log(["event": "selftest_auto", "suite": name, "route": back.route.rawValue, "reply": back.display])
                    }
                    guard expected.checksNetworkReply(id: step["id"] as? String) else { continue }
                } else if let w = step["wavAuto"] as? String {
                    let url = AppModel.docs.appendingPathComponent(w)
                    let t0 = Date()
                    let en = await speech.recognizeFile(url)
                    let enMs = Int(Date().timeIntervalSince(t0) * 1000)
                    var hiText = "", hiMs = 0
                    if #available(iOS 26.0, *), let d = dictation as? HindiDictation, let buf = HindiDictation.readFile(url) {
                        let t1 = Date(); hiText = (try? await d.transcribe([buf])) ?? ""; hiMs = Int(Date().timeIntervalSince(t1) * 1000)
                    }
                    let pick = ASRChooser.pick(en: en.text, enConfidence: en.confidence, hi: hiText)
                    log(["event": "asr_test", "suite": name, "id": step["id"] as? String ?? "", "expect_lang": step["lang"] as? String ?? "",
                         "expect": step["text"] as? String ?? "", "en": en.text, "en_conf": en.confidence ?? -1, "en_ms": enMs,
                         "hi": hiText, "hi_ms": hiMs, "picked": pick.text, "picked_hindi": pick.hindi, "reason": pick.reason])
                    // "handle": true also sends the picked transcript through the assistant (vault, routing), like a live turn.
                    guard step["handle"] as? Bool == true else { continue }
                    let before = assistant.vault.labels.count
                    let handled = await assistant.handle(pick.text, langHint: pick.hindi ? .hi : nil)
                    r = handled
                    log(["event": "asr_handled", "suite": name, "id": step["id"] as? String ?? "", "route": handled.route.rawValue,
                         "vault_added": assistant.vault.labels.count - before, "user": handled.userDisplay, "reply": handled.display])
                } else if let img = step["image"] as? String {
                    let image = UIImage(contentsOfFile: AppModel.docs.appendingPathComponent(img).path) ?? UIImage()
                    let ocr = await OCR.read(image)
                    log(["event": "ocr_test", "suite": name, "id": step["id"] as? String ?? "", "ocr": ocr])
                    r = await assistant.handleCamera(ocrText: ocr)
                }
                else if let c = step["camera"] as? String { r = await assistant.handleCamera(ocrText: c) }
                else if let wav = step["wav"] as? String {
                    var heard = ""
                    if #available(iOS 26.0, *), let d = dictation as? HindiDictation, let buf = HindiDictation.readFile(AppModel.docs.appendingPathComponent(wav)) {
                        heard = (try? await d.transcribe([buf])) ?? ""
                    }
                    if heard.isEmpty { heard = await whisperTranscribeFile(wav) ?? "" }
                    r = await assistant.handle(heard, langHint: Text.hasDevanagari(heard) ? .hi : nil)
                }
                else { r = await assistant.handle(step["say"] as? String ?? "") }
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                let why = expected.failures(for: r, includeTestValues: false)
                let ok = why.isEmpty
                let s = (step["severity"] as? String).flatMap { sev[$0] != nil ? $0 : nil } ?? "major"
                sev[s]![1] += 1
                if ok { pass += 1; sev[s]![0] += 1 } else { fail += 1; fails.append("\(step["id"] as? String ?? "?") [\(s)] \(why.joined(separator: ", "))") }
                log(["event": "selftest_turn", "suite": name, "id": step["id"] as? String ?? "", "route": r?.route.rawValue ?? "none", "ms": ms,
                     "ok": ok, "cost_inr": r?.costINR ?? 0, "user": r?.userDisplay ?? "", "reply": r?.display ?? ""])
            }
            let leaks = assistant.cloudLog.filter { e in privateValues.contains { e.body.lowercased().contains($0) } }.count
            let summary: [String: Any] = ["suite": name, "pass": pass, "fail": fail, "leaks": leaks, "cost_inr": assistant.totalCostINR,
                                          "cloud_calls": assistant.cloudLog.count, "fails": fails, "severity": sev]
            board.append(summary)
            log(["event": "selftest_suite"].merging(summary) { a, _ in a })
        }
        forcedOffline = false
        if let d = try? JSONSerialization.data(withJSONObject: board, options: [.prettyPrinted]) {
            try? d.write(to: AppModel.docs.appendingPathComponent("phone-scoreboard.json"))
        }
        log(["event": "selftest_done", "suites": board.count])
        // Test PINs, passwords and facts must never stay behind for the real user ("perfect" from a test clip
        // once blocked "find me the perfect bus" as a saved secret).
        clearAll()
    }

    // MARK: Talking

    func pressMic() {
        guard ready, !listening else { return }
        speaker.stop()
        wake.pause("talk")                  // one mic at a time: the wake listener lets go first
        partial = ""
        pressStart = Date()
        do {
            try speech.start(useApple: inputLang == .auto)
            listening = true
            Chime.start()
        } catch {
            status = "Mic error: \(error.localizedDescription)"
        }
    }

    func releaseMic() {
        guard listening else { return }
        listening = false
        Chime.stop()
        let fromGlasses = handsFree
        handsFree = false
        silenceTask?.cancel()
        silenceTask = nil
        Task {
            let (appleText, samples) = await speech.stop()
            var text = appleText
            var hint: ReplyLang? = nil
            if inputLang == .hindi || appleText.isEmpty {
                if let w = await transcribeHindiBuffers(speech.lastBuffers, samples: samples) { text = w; hint = Text.hasDevanagari(w) ? .hi : nil }
            } else if #available(iOS 26.0, *), let d = dictation as? HindiDictation {
                let t0 = Date()
                let hiText = (try? await d.transcribe(speech.lastBuffers)) ?? ""
                let pick = ASRChooser.pick(en: appleText, enConfidence: speech.lastConfidence, hi: hiText)
                log(["event": "asr_pick", "hindi": pick.hindi, "reason": pick.reason, "dictation_ms": Int(Date().timeIntervalSince(t0) * 1000),
                     "en_conf": speech.lastConfidence ?? -1])
                text = pick.text
                hint = pick.hindi ? .hi : nil
            }
            partial = ""
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                status = fromGlasses ? "Didn't catch that. Double-tap the glasses and speak." : "Didn't catch that. Hold the button while you speak."
                return
            }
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

    // MARK: Glasses

    private func partialChanged(_ t: String) {
        partial = t
        if t != heardText, !t.trimmingCharacters(in: .whitespaces).isEmpty { heardText = t; heardAt = Date() }
    }

    /// Touchpad double-tap: the first starts listening, the next one stops. While listening this way,
    /// 1.6 s of silence after speech also stops it (English/Hinglish, where live text shows speech).
    func glassesTalkTap() {
        if listening { log(["event": "glasses_talk_stop", "by": "tap"]); releaseMic(); return }
        guard ready else { status = "Still loading the model…"; return }
        pressMic()
        guard listening else { return }
        handsFree = true
        heardText = ""
        heardAt = Date()
        status = "Listening through the glasses… tap again to stop"
        log(["event": "glasses_talk_start", "audio": AudioRoute.describe])
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, self.listening, self.handsFree else { return }
                let quiet = Date().timeIntervalSince(self.heardAt)
                let total = Date().timeIntervalSince(self.pressStart)
                let liveText = self.inputLang == .auto
                let reason: String?
                if liveText, !self.heardText.isEmpty, quiet > 1.6 { reason = "silence" }
                else if liveText, self.heardText.isEmpty, total > 7 { reason = "nothing heard" }
                else if total > 15 { reason = "max length" }
                else { reason = nil }
                if let reason {
                    self.log(["event": "glasses_talk_stop", "by": reason, "secs": total])
                    self.releaseMic()
                    return
                }
            }
        }
    }

    /// Capture button (or the Look button while the glasses are connected): read what the glasses see.
    func lookThroughGlasses() {
        guard ready else { status = "Still loading the model…"; return }
        guard !looking, !thinking else { return }
        if listening { releaseMic() }
        speaker.stop()
        looking = true
        status = "Looking through the glasses…"
        Task {
            let img = await glasses.grabFrame()
            looking = false
            guard let img else {
                status = "Couldn't get a picture from the glasses (\(glasses.cameraState)). Try the phone camera."
                speaker.say("I couldn't see through the glasses. Please try the phone camera.")
                return
            }
            lastGlassesFrame = img
            look(img, source: "glasses")
        }
    }

    func look(_ image: UIImage, source: String = "phone") {
        Task {
            thinking = true
            replyStart = Date()
            firstWordAt = nil
            let text = await OCR.read(image)
            log(["event": "look", "source": source, "ocr_chars": text.count,
                 "w": Int(image.size.width), "h": Int(image.size.height),
                 "ocr_ms": Int(Date().timeIntervalSince(replyStart) * 1000)])
            let lang: ReplyLang = inputLang == .hindi ? .hi : .en
            let r = await assistant.handleCamera(ocrText: text, lang: lang)
            speaker.say(r.text)
            record(r)
            thinking = false
        }
    }

    func record(_ r: Reply) {
        let ms = Int(Date().timeIntervalSince(replyStart) * 1000)
        if let s = r.reveal { showSecret(s.label, s.value) }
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

    // MARK: Secrets on screen (R1)

    /// Face ID (or the passcode) before a secret is shown or memory is wiped. Skipped, and logged as skipped, during the self-test.
    func verifyOwner(_ reason: String) async -> Bool {
        if selfTestRunning {
            log(["event": "auth_skipped", "why": "self-test", "reason": reason, "result": selfTestAuthPasses])
            return selfTestAuthPasses
        }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            log(["event": "auth", "ok": false, "reason": reason, "error": err?.localizedDescription ?? "unavailable"])
            return false
        }
        do {
            let ok = try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            log(["event": "auth", "ok": ok, "reason": reason])
            return ok
        } catch {
            log(["event": "auth", "ok": false, "reason": reason, "error": error.localizedDescription])
            return false
        }
    }

    /// Shows the value in a banner for 10 seconds. It is never spoken and never logged.
    func showSecret(_ label: String, _ value: String) {
        let s = RevealedSecret(label: label, value: value)
        revealed = s
        revealHide?.cancel()
        revealHide = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self, self.revealed?.id == s.id else { return }
            self.revealed = nil
        }
    }

    func hideSecret() {
        revealHide?.cancel()
        revealed = nil
    }

    // R6: every string in a log line has vault values masked with • before it is written.
    func log(_ obj: [String: Any]) {
        let secrets = vault.allValues
        var o = secrets.isEmpty ? obj : (SecretForms.maskForLog(obj, values: secrets) as? [String: Any] ?? obj)
        o["t"] = ISO8601DateFormatter().string(from: Date())
        guard let d = try? JSONSerialization.data(withJSONObject: o), var line = String(data: d, encoding: .utf8) else { return }
        line += "\n"
        let url = AppModel.docs.appendingPathComponent("onevoice-log.jsonl")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }
}
