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
    var supportingFactIDs: [UUID]
    var firstWordMs: Int?
    var costINR: Double
}

enum InputLang: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case english = "English"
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
    @Published var lastGlassesFrame: UIImage?     // the last picture the glasses took, shown for the judges
    @Published var looking = false
    @Published private(set) var selfTestRunning = false
    @Published private(set) var transcribing = false
    @Published private var session: UUID?
    private var responseID = UUID()
    private var muted = false
    private var reconnect: Task<Void, Never>?
    private var restoredWhileBusy = false
    @Published private(set) var pendingSearchCount = 0
    @Published private(set) var checkingQueuedSearch = false
    @Published private(set) var waitingForPermission = false
    @Published private(set) var waitingToRetry = false
    @Published private(set) var needsNewConnection = false
    @Published private(set) var queuedText: [String] = []
    @Published private var sendingText = false
    var canType: Bool { canStart || sendingText }
    private var activeOutput: String?
    private var timer = ConversationTiming(now: 0)
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var conversationActive: Bool { session != nil }
    var canStart: Bool { ready && !selfTestRunning && !listening && !transcribing && !thinking && !looking && !conversationActive && !sendingText }
    private var output: String? { AVAudioSession.sharedInstance().currentRoute.outputs.first?.uid }

    let speech = SpeechInput()
    let speaker = Speaker()
    let net = NetworkWatch()
    let vault = KeychainVault()
    let engine = LlamaEngine()
    let glasses = Glasses()
    let wake = WakeWord()                   // "Hey One Voice", remembers the menu toggle (Wake.swift)
    let pocket = PocketMode()               // screen off when covered, app stays in front (Wake.swift)
    private var glassesWatch: AnyCancellable?
    private var watches = Set<AnyCancellable>()
    private var handsFree = false
    private var heardText = ""
    private var silenceTask: Task<Void, Never>?
    private var transcriptionTask: Task<Void, Never>?
    private let transcriptionDeadline = TranscriptionDeadline()
    private var transcriptionStage = ""
    var whisper: AnyObject?            // set when the Whisper model is present (Hindi)
    var dictation: AnyObject?          // Apple's on-device Hindi dictation (iOS 26), once its model is installed
    var assistant: Assistant!
    var policy: Policy
    private var pressStart: TimeInterval = 0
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
        assistant.headsetConnected = { AudioRoute.headset }
        assistant.authenticate = { [weak self] reason in await self?.verifyOwner(reason) ?? false }
        assistant.onEvent = { [weak self] e in DispatchQueue.main.async { self?.log(e) } }
        assistant.onCloudStart = { [weak self] lang in
            DispatchQueue.main.async { if let self, self.thinking && !self.selfTestRunning && !self.muted { self.speaker.say(L.checking(lang)) } }
        }
        online = net.online
        net.onChange = { [weak self] ok in
            guard let self else { return }
            if ok && !self.online { self.restoredWhileBusy = true }
            self.online = ok
            self.log(["event": "network", "online": ok])
            // Duplicate path notifications must never interrupt an in-flight lookup.
            if !self.thinking { self.refreshSearchQueue() }
        }
        speaker.onStartSpeaking = { [weak self] in
            DispatchQueue.main.async { if self?.firstWordAt == nil { self?.firstWordAt = Date() } }
        }
        speaker.onLog = { [weak self] rec in DispatchQueue.main.async { self?.log(rec) } }   // voice used + time to first audio, per utterance
        speech.onPartial = { [weak self] t in DispatchQueue.main.async { self?.partialChanged(t) } }
        speech.onActivity = { [weak self] in
            guard let self, self.listening, self.heardText.isEmpty, self.now - self.pressStart > 0.45 else { return }
            self.timer.heardSpeech(now: self.now)
        }
        speech.onRouteChangeWhileRecording = { [weak self] in
            guard let self else { return }
            self.log(["event": "audio_route_changed_while_recording"])
            self.cancelCapture("Audio changed. Tap to try again.")
        }
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.conversationActive, self.activeOutput != self.output else { return }
            self.endConversation("Audio output changed. Conversation ended.", keepSearches: true)
        }.store(in: &watches)
        center.publisher(for: UIApplication.willResignActiveNotification).sink { [weak self] _ in
            self?.hideSecret()
        }.store(in: &watches)
        center.publisher(for: UIApplication.didBecomeActiveNotification).sink { [weak self] _ in
            guard let self, !self.thinking else { return }
            self.refreshSearchQueue()
        }.store(in: &watches)
        for event in [UIApplication.didEnterBackgroundNotification, AVAudioSession.interruptionNotification] {
            center.publisher(for: event).receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self else { return }
                if event == AVAudioSession.interruptionNotification { self.reactivateAudio = true }
                self.queuedText.removeAll()
                self.cancelCapture("Listening stopped.")
            }.store(in: &watches)
        }
        glassesWatch = glasses.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        glasses.$connected.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] connected in
            guard let self, connected, !self.conversationActive, !self.listening, !self.transcribing,
                  !self.speaker.isBusy, !self.thinking else { return }
            if AudioRoute.preferGlasses() { self.wake.pause("glasses audio") }
        }.store(in: &watches)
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
            let secs = Date().timeIntervalSince(t0)
            status = String(format: "Ready · Gemma 4 E2B on this phone · %.1fs · voice %@", secs, speaker.voiceName)
            log(["event": "model_loaded", "secs": secs, "english_on_device": speech.onDeviceEnglish, "voice": speaker.voiceName,
                 "route": AudioRoute.describe, "glasses": glasses.summary])
        } catch {
            status = "Model failed: \(error.localizedDescription)"
            return
        }
        log(["event": "ocr_languages", "languages": OCR.supportedLanguages])
        await prepareDictation()
        if dictation == nil { await loadWhisperIfPresent() }   // Whisper only if Apple's Hindi dictation is unavailable
        log(["event": "selftest_check", "exists": FileManager.default.fileExists(atPath: AppModel.docs.appendingPathComponent("autotest.json").path)])
        let readyStatus = status
        await runSelfTestIfRequested()
        status = readyStatus
        ready = true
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
        let verification = obj["verification"] as? Bool == true
        let suites = (obj["suites"] as? [[String: Any]]) ?? [obj]
        log(["event": "selftest_start", "suites": suites.count])
        selfTestRunning = true
        defer { selfTestRunning = false }
        var board = [[String: Any]]()
        for suite in suites {
            let name = suite["name"] as? String ?? ""
            status = "Running checks · " + name + " · microphone paused"
            let configuration = assistant.policy.merged(with: suite["policy"] as? [String: Any] ?? [:])
            let service: CloudService? = verification ? TestOnlyCloud() : assistant.cloud
            let test = SelfTestSession(policy: configuration, llm: engine, cloud: service,
                                       online: { [weak net] in verification || net?.online == true })
            test.assistant.headsetConnected = { AudioRoute.headset }
            test.assistant.onEvent = { [weak self] event in
                DispatchQueue.main.async {
                    self?.log(event.merging(["scope": "selftest", "suite": name]) { _, tag in tag })
                }
            }
            let privateValues = (suite["privateValues"] as? [String] ?? []).map { $0.lowercased() }
            var pass = 0, fail = 0
            var fails = [String]()
            var sev: [String: [Int]] = ["blocker": [0, 0], "major": [0, 0], "minor": [0, 0]]
            for step in suite["steps"] as? [[String: Any]] ?? [] {
                if let a = step["auth"] as? String { test.controls.authPasses = (a != "fail"); continue }
                let expected = ReplyExpectation(routes: step["expectRoute"] as? [String],
                                                required: step["mustContain"] as? [String],
                                                forbidden: step["mustNotContain"] as? [String])
                let t0 = Date()
                let r: Reply?
                if let n = step["network"] as? String {
                    test.controls.offline = (n == "off")
                    r = n == "on" ? await test.assistant.networkCameBack() : nil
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
                    let before = test.assistant.vault.labels.count
                    if pick.needsRetry || VoiceCredentialGuard.needsClarification(selected: pick.text, en: en.text, hi: hiText, vault: test.assistant.vault) {
                        test.assistant.cancelConfirmations()
                        log(["event": "voice_secret_retry", "scope": "selftest", "suite": name, "id": step["id"] as? String ?? ""])
                        r = nil
                    } else {
                        let handled = await test.assistant.handle(pick.text, langHint: pick.hindi ? .hi : nil, voiceInput: true)
                        r = handled
                        log(["event": "asr_handled", "suite": name, "id": step["id"] as? String ?? "", "route": handled.route.rawValue,
                             "vault_added": test.assistant.vault.labels.count - before, "user": handled.userDisplay, "reply": handled.display])
                    }
                } else if let img = step["image"] as? String {
                    let image = UIImage(contentsOfFile: AppModel.docs.appendingPathComponent(img).path) ?? UIImage()
                    let ocr = await OCR.read(image)
                    log(["event": "ocr_test", "suite": name, "id": step["id"] as? String ?? "", "ocr": ocr])
                    r = await test.assistant.handleCamera(ocrText: ocr)
                }
                else if let c = step["camera"] as? String { r = await test.assistant.handleCamera(ocrText: c) }
                else if let wav = step["wav"] as? String {
                    var heard = ""
                    if #available(iOS 26.0, *), let d = dictation as? HindiDictation, let buf = HindiDictation.readFile(AppModel.docs.appendingPathComponent(wav)) {
                        heard = (try? await d.transcribe([buf])) ?? ""
                    }
                    if heard.isEmpty { heard = await whisperTranscribeFile(wav) ?? "" }
                    r = await test.assistant.handle(heard, langHint: Text.hasDevanagari(heard) ? .hi : nil)
                }
                else { r = await test.assistant.handle(step["say"] as? String ?? "") }
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                let why = expected.failures(for: r, includeTestValues: false)
                let ok = why.isEmpty
                let s = (step["severity"] as? String).flatMap { sev[$0] != nil ? $0 : nil } ?? "major"
                sev[s]![1] += 1
                if ok { pass += 1; sev[s]![0] += 1 } else { fail += 1; fails.append("\(step["id"] as? String ?? "?") [\(s)] \(why.joined(separator: ", "))") }
                log(["event": "selftest_turn", "suite": name, "id": step["id"] as? String ?? "", "route": r?.route.rawValue ?? "none", "ms": ms,
                     "ok": ok, "reason": r?.reason ?? "", "simulated_cloud": verification, "cost_inr": r?.costINR ?? 0, "user": r?.userDisplay ?? "", "reply": r?.display ?? ""])
            }
            let leaks = test.assistant.cloudLog.filter { e in privateValues.contains { e.body.lowercased().contains($0) } }.count
            var summary: [String: Any] = ["suite": name, "simulated_cloud": verification, "pass": pass, "fail": fail, "leaks": leaks, "cost_inr": test.assistant.totalCostINR,
                                          "cloud_calls": test.assistant.cloudLog.count, "fails": fails, "severity": sev]
            if verification {
                let bodies = test.assistant.cloudLog.map(\.body)
                let expected = suite["expectedQueries"] as? [String] ?? []
                summary["payloads_match"] = bodies == expected
            }
            board.append(summary)
            log(["event": "selftest_suite"].merging(summary) { a, _ in a })
        }
        if let d = try? JSONSerialization.data(withJSONObject: board, options: [.prettyPrinted]) {
            try? d.write(to: AppModel.docs.appendingPathComponent(verification ? "phone-verification.json" : "phone-scoreboard.json"))
        }
        log(["event": "selftest_done", "suites": board.count])
    }

    // MARK: Talking

    func startConversation() {
        guard canStart, UIApplication.shared.applicationState == .active else { return }
        session = UUID()
        activeOutput = output
        log(["event": "conversation_start"])
        listenHandsFree()
    }

    func endConversation(_ message: String = "Conversation ended. Your chat is still here.", keepSearches: Bool = false) {
        guard conversationActive else { return }
        session = nil
        muted = true
        responseID = UUID()
        speaker.stop()
        if keepSearches { assistant.cancelConfirmations() }
        else { assistant.cancelPendingActions() }
        refreshSearchQueue()
        cancelCapture(message)
        log(["event": "conversation_end"])
    }

    func cancelTranscription() {
        guard transcribing else { return }
        cancelCapture("Transcription cancelled. Ready to try again.")
    }

    private func cancelCapture(_ message: String) {
        if conversationActive { endConversation(message, keepSearches: true); return }
        silenceTask?.cancel()
        silenceTask = nil
        captureID = UUID()
        transcriptionDeadline.cancel()
        transcriptionTask?.cancel()
        transcriptionTask = nil
        if transcribing {
            log(["event": "asr_cancel", "stage": transcriptionStage])
            assistant.cancelConfirmations()
        }
        if listening || transcribing { speech.discard() }
        transcribing = false
        listening = false
        handsFree = false
        heardText = ""
        partial = ""
        if !selfTestRunning && ready { status = message }
    }

    func pressMic() {
        guard canStart else { return }
        openMic()
    }

    private var captureID = UUID()
    private var reactivateAudio = false

    private func openMic() {
        guard UIApplication.shared.applicationState == .active else { endConversation(keepSearches: true); return }
        speaker.stop()
        if reactivateAudio {
            AudioRoute.configure()
            reactivateAudio = false
            if conversationActive { activeOutput = output }
        }
        wake.pause("talk")                  // one mic at a time: the wake listener lets go first
        partial = ""
        captureID = UUID()
        pressStart = now
        timer = ConversationTiming(now: now)
        heardText = ""
        do {
            try speech.start(useApple: inputLang != .hindi)
            listening = true
            log(["event": "mic_open", "language": inputLang.rawValue,
                 "input": AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType.rawValue ?? "none"])
            Chime.start()
        } catch {
            endConversation(keepSearches: true)
            status = "Mic error: \(error.localizedDescription)"
        }
    }

    func releaseMic() {
        guard listening else { return }
        listening = false
        Chime.stop()
        let current = session
        let capture = captureID
        transcribing = true
        status = "Transcribing…"
        let fromGlasses = handsFree
        handsFree = false
        silenceTask?.cancel()
        silenceTask = nil
        let began = now
        transcriptionStage = "stop"
        log(["event": "asr_start", "recording_ms": Int((now - pressStart) * 1000)])
        transcriptionDeadline.start(capture) { [weak self] in
            guard let self, self.captureID == capture, self.transcribing else { return }
            self.log(["event": "asr_timeout", "stage": self.transcriptionStage,
                      "ms": Int((self.now - began) * 1000)])
            self.cancelCapture("Speech recognition timed out. Please try again or type.")
        }
        transcriptionTask = Task {
            guard capture == captureID, !Task.isCancelled else { return }
            let (appleText, samples) = await speech.stop(needsSamples: whisper != nil)
            guard capture == captureID, current == session, !Task.isCancelled else { return }
            let buffers = speech.lastBuffers
            log(["event": "asr_stop_done", "ms": Int((now - began) * 1000),
                 "frames": buffers.reduce(0) { $0 + Int($1.frameLength) }, "english_chars": appleText.count])
            var text = appleText
            var hiText = ""
            var hint: ReplyLang? = nil
            var retryLanguage = false
            if buffers.isEmpty || (inputLang == .english && appleText.isEmpty) {
                retryLanguage = true
            } else if inputLang == .hindi || (appleText.isEmpty && dictation == nil) {
                transcriptionStage = "hindi"
                log(["event": "asr_hindi_start"])
                if let w = await transcribeHindiBuffers(buffers, samples: samples) { text = w; hiText = w; hint = Text.hasDevanagari(w) ? .hi : nil }
            } else if #available(iOS 26.0, *), let d = dictation as? HindiDictation {
                transcriptionStage = "hindi"
                log(["event": "asr_hindi_start"])
                let t0 = Date()
                hiText = (try? await d.transcribe(buffers)) ?? ""
                guard capture == captureID, current == session, !Task.isCancelled else { return }
                let pick = ASRChooser.pick(en: appleText, enConfidence: speech.lastConfidence, hi: hiText)
                log(["event": "asr_pick", "hindi": pick.hindi, "reason": pick.reason, "dictation_ms": Int(Date().timeIntervalSince(t0) * 1000),
                     "en_conf": speech.lastConfidence ?? -1])
                // Keep both hypotheses for the credential veto even in English mode.
                retryLanguage = pick.needsRetry
                if inputLang == .english {
                    text = appleText
                    hint = .en
                } else {
                    text = pick.text
                    hint = pick.hindi ? .hi : nil
                }
            }
            guard capture == captureID, current == session, !Task.isCancelled,
                  transcriptionDeadline.finish(capture) else { return }
            transcriptionTask = nil
            log(["event": "asr_done", "ms": Int((now - began) * 1000)])
            partial = ""
            heardText = ""
            transcribing = false
            if inputLang == .english { hint = .en }
            if retryLanguage {
                assistant.cancelConfirmations()
                status = "I didn’t catch that clearly. Please repeat the question or type it."
                log(["event": "asr_retry"])
                speaker.say(status)
            } else if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                endConversation(keepSearches: true)
                status = fromGlasses ? "Didn't catch that. Tap to try again." : "Didn't catch that. Hold the button while you speak."
                return
            }
            if !retryLanguage {
                if current != nil, ConversationTiming.isStop(text) { endConversation(); return }
                await respondToVoice(text, hint: hint, en: appleText, hi: hiText)
            }
            guard let current, session == current else { return }
            if revealed != nil { endConversation(); return }
            await resumeConversation(current)
        }
    }

    private func resumeConversation(_ current: UUID) async {
        while session == current, !Task.isCancelled {
            status = "Conversation on · wait for the listening tone"
            speaker.recoverDroppedUtterance()
            if timer.readyToListen(now: now, speaking: speaker.isBusy) {
                if readyForSearch {
                    await answerPendingQuestion()
                    timer = ConversationTiming(now: now)
                    continue
                }
                listenHandsFree()
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private var readyForSearch: Bool {
        online && net.online && !thinking && !checkingQueuedSearch && !transcribing &&
        !speaker.isBusy && revealed == nil && UIApplication.shared.applicationState == .active &&
        assistant.cloud != nil && assistant.canReplayLookup
    }

    /// The conversation loop owns the gaps between spoken turns. Otherwise one
    /// worker drains this chat's queue, yielding to dictation, approval and playback.
    private func refreshSearchQueue() {
        if restoredWhileBusy && online {
            assistant.connectionRestored()
            restoredWhileBusy = false
        }
        pendingSearchCount = assistant.pendingLiveCount
        waitingForPermission = assistant.awaitingConfirmation
        waitingToRetry = assistant.waitingToRetry
        needsNewConnection = assistant.needsNewConnection
        guard pendingSearchCount > 0, online, reconnect == nil, !selfTestRunning,
              UIApplication.shared.applicationState == .active else { return }
        reconnect = Task { @MainActor [weak self] in
            defer { self?.reconnect = nil }
            while let self, !Task.isCancelled, self.online, self.pendingSearchCount > 0,
                  UIApplication.shared.applicationState == .active {
                if self.canStart && self.wake.state != "heard" {
                    self.speaker.recoverDroppedUtterance()
                    if self.readyForSearch { await self.answerPendingQuestion() }
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    func retryQueuedSearches() {
        guard canStart, online, !checkingQueuedSearch else { return }
        assistant.connectionRestored()
        refreshSearchQueue()
    }

    func cancelQueuedSearches() {
        guard canStart, !checkingQueuedSearch else { return }
        assistant.cancelQueuedSearches()
        refreshSearchQueue()
        status = "Pending searches cancelled"
        log(["event": "lookup_cancelled"])
    }

    private func answerPendingQuestion() async {
        guard !listening, readyForSearch else { return }
        let route = output
        wake.pause("search")
        beginReply()
        checkingQueuedSearch = true
        status = "Checking online…"
        let id = responseID
        defer {
            checkingQueuedSearch = false
            thinking = false
            syncCloudLog()
            if id == responseID { status = "Ready for your next question" }
        }
        guard let answer = await assistant.networkCameBack(), !Task.isCancelled, responseID == id else { return }
        if route == output && UIApplication.shared.applicationState == .active { speaker.say(answer.text) }
        record(answer)
    }

    /// Keep follow-ups in order even if the previous typed turn is generating.
    /// A queued "yes" can never pre-authorize an action the user hasn't seen.
    func sendTyped(_ text: String) {
        guard canType, !text.isEmpty else { return }
        queuedText.append(text)
        guard !sendingText else { return }
        sendingText = true
        speaker.stop()
        wake.pause("typing")
        Task {
            defer { sendingText = false }
            var first = true
            while !queuedText.isEmpty {
                let next = queuedText.removeFirst()
                if !first { assistant.cancelConfirmations() }
                await respond(next, hint: nil)
                first = false
            }
        }
    }

    private func beginReply() {
        thinking = true
        muted = false
        responseID = UUID()
        replyStart = Date()
        firstWordAt = nil
    }

    func ask(_ text: String, hint: ReplyLang? = nil, wakeTranscript: String = "") async {
        guard canStart else { return }
        speaker.stop()
        await respondToVoice(text, hint: inputLang == .english ? .en : hint, en: wakeTranscript)
    }

    private func respondToVoice(_ heard: String, hint: ReplyLang?, en: String = "", hi: String = "") async {
        // Every voice command is in Latin letters and starts after the wake word ("हे बंधु रिमेम्बर…" → "remember…").
        var text = WakeListener.stripLeadingWake(heard)
        if Text.hasDevanagari(text) { text = WakeListener.stripLeadingWake(Romanize.latin(text)) }
        if let reason = VoiceCredentialGuard.retryReason(selected: text, en: en, hi: hi, vault: vault) {
            assistant.cancelConfirmations()
            let lang = hint ?? Text.detectLang(text)
            switch reason {
            case .replacement:
                status = L.pick(lang, "I can’t replace a saved secret by voice. Type the update on the phone.",
                    "आवाज़ से सेव किया हुआ गुप्त कोड नहीं बदल सकती। फ़ोन पर टाइप करें।",
                    "Saved secret voice se change nahi hoga. Phone par type karein.")
            case .disagreement:
                status = L.pick(lang, "The two readings disagree. Nothing was saved. Please type it on the phone.",
                    "दोनों बार अलग सुनाई दिया। कुछ सेव नहीं हुआ। फ़ोन पर टाइप करें।",
                    "Dono readings alag hain. Kuch save nahi hua. Phone par type karein.")
            case .unclear:
                status = L.pick(lang, "I couldn’t verify the whole phrase. Nothing was saved. Say it slowly or type it.",
                    "पूरी बात साफ़ नहीं सुनी। कुछ सेव नहीं हुआ। धीरे बोलें या टाइप करें।",
                    "Poori baat clear nahi thi. Kuch save nahi hua. Dheere boliye ya type karein.")
            }
            log(["event": "voice_secret_retry", "reason": reason.rawValue])
            speaker.say(status)
            return
        }
        if VoiceCameraCommand.matches(text) {
            assistant.cancelConfirmations()
            guard VoiceCameraCommand.matches(text, en: en, hi: hi) else {
                status = "I heard conflicting instructions. The camera stayed off."
                speaker.say(status)
                return
            }
            let lang = hint ?? Text.detectLang(text)
            log(["event": "voice_capture", "glasses": glasses.connected])
            guard glasses.connected else {
                status = L.pick(lang, "The glasses aren't connected. Tap Look to use the phone camera.",
                                "चश्मा जुड़ा नहीं है। फ़ोन कैमरे के लिए Look दबाइए।",
                                "Glasses connected nahi hain. Phone camera ke liye Look dabaiye.")
                speaker.say(status)
                return
            }
            beginReply()
            await captureFrame(lang: lang)
            return
        }
        await respond(text, hint: hint, voiceInput: true)
    }

    private func respond(_ text: String, hint: ReplyLang?, voiceInput: Bool = false) async {
        beginReply()
        status = "Thinking…"
        defer { thinking = false }
        let id = responseID
        var streamed = false
        let r = await assistant.handle(text, langHint: hint, voiceInput: voiceInput) { [weak self] tok in
            streamed = true
            DispatchQueue.main.async {
                if let self, self.responseID == id { self.speaker.feed(tok) }
            }
        }
        guard id == responseID else { assistant.cancelConfirmations(); syncCloudLog(); return }
        if streamed && r.spokeEarly { speaker.flush() } else { speaker.say(r.text) }
        record(r)
        status = "Ready for your next question"
    }

    private func partialChanged(_ t: String) {
        guard listening else { return }
        partial = t.isEmpty ? "" : "Hearing speech…"
        if t != heardText, !t.trimmingCharacters(in: .whitespaces).isEmpty {
            heardText = t
            timer.heardSpeech(now: now)
        }
    }

    /// A glasses tap remains one-shot unless the user has explicitly started a conversation.
    func glassesTalkTap() {
        if conversationActive { endConversation(); return }
        if listening { releaseMic(); return }
        guard canStart else { return }
        listenHandsFree()
    }

    private func listenHandsFree() {
        openMic()
        guard listening else { return }
        handsFree = true
        status = conversationActive ? "Listening · say “stop listening” or tap End" : "Listening through the glasses… tap again to stop"
        log(["event": conversationActive ? "conversation_listen" : "glasses_talk_start", "audio": AudioRoute.describe])
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled, let self, self.listening, self.handsFree else { return }
                // A silent hands-free mic can yield to a result. Once voice
                // activity begins, always finish the user's turn first.
                if let current = self.session, self.now - self.pressStart > 1,
                   !self.timer.hasHeardSpeech, self.heardText.isEmpty, self.readyForSearch {
                    self.listening = false
                    self.handsFree = false
                    self.captureID = UUID()
                    self.silenceTask = nil
                    self.speech.discard()
                    await self.answerPendingQuestion()
                    self.timer = ConversationTiming(now: self.now)
                    await self.resumeConversation(current)
                    return
                }
                switch self.timer.recording(now: self.now) {
                case .listen: continue
                case .end:
                    self.cancelCapture("No speech heard. Listening stopped.")
                case .submit:
                    self.releaseMic()
                }
                return
            }
        }
    }

    /// A button starts a fresh turn. A voice request already owns the conversation turn.
    func lookThroughGlasses() {
        guard canStart else { return }
        assistant.cancelConfirmations()
        speaker.stop()
        beginReply()
        Task { await captureFrame(lang: inputLang == .hindi ? .hi : .en) }
    }

    private func captureFrame(lang: ReplyLang) async {
        let id = responseID
        defer { looking = false; thinking = false }
        wake.pause("camera")
        looking = true
        status = "Looking through the glasses…"
        let frame = await glasses.grabFrame()
        guard id == responseID, UIApplication.shared.applicationState == .active else { return }
        guard let frame else {
            status = "I couldn't get a picture from the glasses. Try the phone camera."
            speaker.say(status)
            return
        }
        lastGlassesFrame = frame
        await readFrame(frame, source: "glasses", lang: lang, id: id)
    }

    func look(_ image: UIImage, source: String = "phone") {
        guard canStart else { return }
        speaker.stop()
        wake.pause("camera")
        assistant.cancelConfirmations()
        beginReply()
        let id = responseID
        Task {
            defer { thinking = false }
            await readFrame(image, source: source, lang: inputLang == .hindi ? .hi : .en, id: id)
        }
    }

    private func readFrame(_ image: UIImage, source: String, lang: ReplyLang, id: UUID) async {
        status = "Analyzing photo on device…"
        let visionStart = now
        let cues = await SceneVision.analyze(image)
        async let appearance = SceneVision.appearance(image)
        guard id == responseID else { return }
        let sceneMS = Int((now - visionStart) * 1000)
        let text = await OCR.read(image)
        let tones = await appearance
        guard id == responseID else { return }
        let scene = PhotoScene(faces: cues.faces, largestFace: cues.largestFace,
                               labels: cues.labels, light: tones.light, color: tones.color)
        log(["event": "look", "source": source, "ocr_chars": text.count,
             "w": Int(image.size.width), "h": Int(image.size.height),
             "scene_ms": sceneMS, "ocr_ms": Int((now - visionStart) * 1000) - sceneMS])
        let r = await assistant.handleCamera(ocrText: text, lang: lang, scene: scene)
        guard id == responseID, UIApplication.shared.applicationState == .active else { return }
        speaker.say(r.text)
        record(r)
        status = "Ready for your next question"
    }

    private func syncCloudLog() {
        totalCost = assistant.totalCostINR
        cloudLog = assistant.cloudLog
        refreshSearchQueue()
    }

    func record(_ r: Reply) {
        let ms = Int(Date().timeIntervalSince(replyStart) * 1000)
        if let s = r.reveal { showSecret(s.label, s.value) }
        lines.append(ChatLine(user: r.userDisplay, reply: r.display, route: r.route, reason: r.reason, ms: ms, supportingFactIDs: r.supportingFactIDs, firstWordMs: nil, costINR: r.costINR))
        lastRoute = r.route
        syncCloudLog()
        let lineID = lines.last?.id
        let start = replyStart
        let id = responseID
        // First-word time is known once speech starts; fill it in shortly after.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            let first = id == self.responseID ? self.firstWordAt.map { Int($0.timeIntervalSince(start) * 1000) } : nil
            if let i = self.lines.firstIndex(where: { $0.id == lineID }) { self.lines[i].firstWordMs = first }
            self.log(["event": "turn", "route": r.route.rawValue, "reason": r.reason, "lang": r.lang.rawValue, "ms": ms,
                      "first_word_ms": first ?? -1, "cost_inr": r.costINR, "online": self.online,
                      "user": r.route == .camera ? "[photo]" : r.userDisplay, "reply": r.route == .camera ? "[local analysis]" : r.display, "audio": AudioRoute.describe])
        }
    }

    func resetChat() {
        guard canStart else { return }
        speaker.stop()
        hideSecret()
        assistant.resetConversation()
        refreshSearchQueue()
        lines = []; totalCost = 0; cloudLog = []; lastRoute = nil
        log(["event": "reset_chat"])
    }

    func clearAll() {
        guard canStart else { return }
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
            if let text = try? await d.transcribe(buffers), !Task.isCancelled, !text.isEmpty {
                log(["event": "dictation_heard", "ms": Int(Date().timeIntervalSince(t0) * 1000)])
                return text
            }
        }
        guard !Task.isCancelled else { return nil }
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

    /// Live requests always require the device owner.
    func verifyOwner(_ reason: String) async -> Bool {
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
