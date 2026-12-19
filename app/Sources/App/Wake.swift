import AVFoundation
import Combine
import OneVoiceCore
import Speech
import SwiftUI
import UIKit

// MARK: - Wake word ("Hey Bandhu")

/// Listens through the current audio route (the glasses mic when the Ray-Ban is connected) with Apple's
/// on-device en-IN recogniser, and looks only for the wake phrase. Nothing is kept until it hears it.
/// Whatever follows the wake phrase, until a 2 s pause, is the command, so "Hey Bandhu, what's the
/// weather?" works in one go. Recognition never uses the server.
final class WakeListener {
    /// Matched as whole words in the normalized transcript; at the same place the longer phrase is reported.
    /// The wake word is बंधु ("Bandhu", friend). The en-IN recogniser spells it several ways; two-word sound-alikes
    /// ("band who", "bun do") count only after "hey", so "the band who played" does not wake it.
    static let phrases: [String] = [
        "hey bandhu", "hi bandhu", "ok bandhu", "okay bandhu", "hello bandhu",
        "hey bandu", "hey bondhu", "hey bundhu", "hey band who", "hey bun do", "hey bandoo",
        "bandhu", "bandu", "bondhu", "bundhu", "bandhoo", "bandoo", "bandho",
        "हे बंधु", "बंधु", "बन्धु", "बंधू", "बंदु", "बांधु",
        // "Hey One Voice" also wakes it (the product's name).
        "hey one voice", "hi one voice", "ok one voice", "okay one voice", "hey wan voice", "hey won voice", "hey van voice",
        "one voice", "onevoice", "1 voice", "हे वन वॉइस", "वन वॉइस", "वन वॉयस",
    ]
    /// "Bandhu, remember my friend's name is Ishita" → "remember my friend's name is Ishita". A wake word said again
    /// inside a running conversation is not part of the command, and must never end up in a saved fact.
    static func stripLeadingWake(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let extra = ["he bandhu", "hey bandhu ji", "bandhu ji", "hai bandhu", "he one voice"]
        for p in (phrases + extra).sorted(by: { $0.count > $1.count }) {
            let pat = "^\\s*" + NSRegularExpression.escapedPattern(for: p) + "(?=$|[\\s,.!?।])[\\s,.!?।]*"
            if let r = t.range(of: pat, options: [.regularExpression, .caseInsensitive]) {
                let rest = String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { t = rest }
                break
            }
        }
        return t
    }

    private static let phraseWords: [(phrase: String, words: [String])] =
        phrases.map { ($0, $0.split(separator: " ").map(String.init)) }

    private var engine: AVAudioEngine?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-IN"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var rotateTimer: Timer?
    private var silenceTimer: Timer?
    private var maxTimer: Timer?
    private let lock = NSLock()
    private var requestStarted = Date()
    private var quickFailures = 0
    private var command = ""
    private var lastRaw = ""
    private(set) var running = false
    private(set) var armed = false             // the wake phrase was heard; collecting the command

    var onWake: ((_ raw: String, _ phrase: String) -> Void)?
    var onPartial: ((String) -> Void)?
    var onCommand: ((_ command: String, _ raw: String) -> Void)?
    var onError: ((String) -> Void)?

    enum WakeError: LocalizedError {
        case noOnDevice
        var errorDescription: String? { "On-device en-IN speech recognition is not available on this phone" }
    }

    /// False once the audio route or format changed under the engine (glasses connected or dropped).
    var healthy: Bool { running && (engine?.isRunning ?? false) }

    func start() throws {
        guard !running else { return }
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw WakeError.noOnDevice }
        let e = AVAudioEngine()                  // fresh engine each time: picks up the current route (glasses mic)
        let input = e.inputNode
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buf, _ in
            guard let self else { return }
            self.lock.lock(); let r = self.request; self.lock.unlock()
            r?.append(buf)
        }
        e.prepare()
        do { try e.start() } catch { input.removeTap(onBus: 0); throw error }
        engine = e
        running = true
        armed = false
        command = ""
        quickFailures = 0
        newRequest()
        rotateTimer = WakeListener.timer(45, repeats: true) { [weak self] in
            guard let self, !self.armed else { return }
            self.newRequest()                    // keep each recognition stretch short
        }
    }

    private func newRequest() {
        guard running, let recognizer else { return }
        lock.lock(); let old = request; lock.unlock()
        old?.endAudio()
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true   // never the server
        req.addsPunctuation = true               // same as the talk path, so the command reads the same
        req.contextualStrings = ["Bandhu", "Hey Bandhu", "बंधु", "Hey One Voice", "One Voice", "capture this", "what do you see"]
        lock.lock(); request = req; lock.unlock()
        requestStarted = Date()
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.running else { return }
                self.lock.lock(); let current = (req === self.request); self.lock.unlock()
                guard current else { return }
                if let result {
                    self.quickFailures = 0
                    self.heard(result.bestTranscription.formattedString)
                    if result.isFinal { self.armed ? self.finish() : self.newRequest() }
                } else if let error {
                    if self.armed { self.finish(); return }
                    // "No speech" after a long quiet stretch is normal: start a new stretch. Errors that come
                    // straight away, three times running, mean recognition is not working: stop and report.
                    if Date().timeIntervalSince(self.requestStarted) < 2 { self.quickFailures += 1 } else { self.quickFailures = 0 }
                    if self.quickFailures >= 3 {
                        let why = error.localizedDescription
                        self.stop()
                        self.onError?(why)
                        return
                    }
                    self.newRequest()
                }
            }
        }
    }

    /// Lowercase, punctuation and symbols turned into spaces, spaces collapsed: the recogniser keeps revising
    /// commas and capitals ("hey bandhu" → "Hey, Bandhu,"), so the wake phrase is found in this form.
    static func normalize(_ text: String) -> String {
        words(text).map(\.word).joined(separator: " ")
    }

    /// The normalized words of `text`, each with where it ends in the raw text.
    static func words(_ text: String) -> [(word: String, end: String.Index)] {
        var out: [(String, String.Index)] = []
        var current = ""
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            let next = text.index(after: i)
            if c.isWhitespace || c.isPunctuation || c.isSymbol {
                current = ""
            } else {
                current += c.lowercased()
                if next == text.endIndex || { let n = text[next]; return n.isWhitespace || n.isPunctuation || n.isSymbol }() {
                    out.append((current, next))
                }
            }
            i = next
        }
        return out
    }

    /// The wake phrase and the command after it in this version of the transcript, or nil if there is no
    /// wake phrase. Re-found on every partial. The earliest wake phrase wins, so "Hey Bandhu, what is
    /// One Voice?" asks "what is One Voice?". The command keeps the recogniser's own spelling and punctuation.
    static func match(_ text: String) -> (phrase: String, command: String)? {
        let w = words(text)
        guard !w.isEmpty else { return nil }
        var best: (start: Int, count: Int, phrase: String)?
        for (phrase, pw) in phraseWords where pw.count <= w.count {
            for s in 0...(w.count - pw.count) {
                if let b = best, s > b.start { break }
                guard (0..<pw.count).allSatisfy({ w[s + $0].word == pw[$0] }) else { continue }
                if best == nil || s < best!.start || (s == best!.start && pw.count > best!.count) { best = (s, pw.count, phrase) }
                break
            }
        }
        guard let b = best else { return nil }
        let rest = text[w[b.start + b.count - 1].end...].drop { $0.isWhitespace || $0.isPunctuation }   // ", what's…" → "what's…"
        return (b.phrase, String(rest).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The text after the wake phrase, or nil if no wake phrase is in it.
    static func commandAfterWake(_ text: String) -> String? { match(text)?.command }

    private func heard(_ text: String) {
        lastRaw = text
        guard let m = WakeListener.match(text) else {
            // Armed, and the recogniser started a fresh transcript after the wake phrase ("One Voice" … pause …
            // "What is the capital of India?"): the whole new transcript is the command. Without this the command
            // froze at its first words ("what is") and was sent after the 2 s pause.
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard armed, !t.isEmpty, t != command else { return }
            command = t
            onPartial?(command)
            silenceTimer?.invalidate()
            silenceTimer = WakeListener.timer(WakeListener.pauseAllowed(command)) { [weak self] in self?.finish() }
            return
        }
        if !armed {
            armed = true
            onWake?(text, m.phrase)
            maxTimer = WakeListener.timer(15) { [weak self] in self?.finish() }
        } else if m.command == command {
            return                               // same words again: not new speech, keep the pause timer running
        }
        command = m.command
        onPartial?(command)
        silenceTimer?.invalidate()
        silenceTimer = WakeListener.timer(WakeListener.pauseAllowed(command)) { [weak self] in self?.finish() }
    }

    /// How long a pause may last before the command is taken as finished. People pause after the wake word and mid-
    /// sentence ("Hey One Voice… how is my day looking today?"), and the recogniser's partials arrive in bursts, so
    /// 2 s cut questions off. Nothing said yet: 5 s. A sentence that stops on a word that can't end one ("and", "my",
    /// "how", "aur", "ki"…): 4 s. Otherwise 2.8 s.
    static func pauseAllowed(_ command: String) -> TimeInterval {
        let t = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return 5.0 }
        let last = t.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last.map(String.init) ?? ""
        let unfinished: Set<String> = ["and", "or", "but", "the", "a", "an", "my", "your", "is", "are", "was", "to", "of", "for", "in", "on",
                                       "at", "with", "how", "what", "when", "where", "which", "who", "why", "about", "like", "so", "then",
                                       "aur", "ya", "ki", "ka", "ke", "ko", "se", "mein", "par", "kya", "kab", "kahan", "kaise", "kaun",
                                       "mera", "meri", "mere", "toh", "phir", "और", "या", "की", "का", "के", "को", "से", "में", "क्या"]
        if unfinished.contains(last) || t.hasSuffix(",") { return 4.0 }
        return 2.8
    }

    /// A main-run-loop timer that also fires while the chat is being scrolled.
    private static func timer(_ secs: TimeInterval, repeats: Bool = false, _ fire: @escaping () -> Void) -> Timer {
        let t = Timer(timeInterval: secs, repeats: repeats) { _ in fire() }
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    private func finish() {
        guard running, armed else { return }
        let cmd = command, raw = lastRaw
        stop()
        onCommand?(cmd, raw)
    }

    func stop() {
        guard running else { return }
        running = false
        armed = false
        command = ""
        rotateTimer?.invalidate(); rotateTimer = nil
        silenceTimer?.invalidate(); silenceTimer = nil
        maxTimer?.invalidate(); maxTimer = nil
        lock.lock(); let old = request; request = nil; lock.unlock()
        old?.endAudio()
        task?.cancel()
        task = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

/// The wake word, on by default. Runs only while nothing else uses the mic or the speaker:
/// it lets go when a tap or hold starts, while One Voice thinks or speaks, and comes back 0.8 s after
/// everything is quiet. Tap-to-talk on the glasses and hold-to-talk on the phone stay the main triggers.
@MainActor
final class WakeWord: ObservableObject {
    static let defaultsKey = "onevoice.wakeWord"

    // On by default (the toggle in the menu still turns it off, and that choice is remembered).
    @Published var enabled: Bool = (UserDefaults.standard.object(forKey: WakeWord.defaultsKey) as? Bool) ?? true {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: WakeWord.defaultsKey)
            model?.log(["event": "wake_word", "on": enabled])
            if enabled {
                model?.status = "Wake word on: say “Bandhu” and your question"
                startLoop()
            } else {
                loop?.cancel(); loop = nil
                if listener.running { listener.stop() }
                state = "off"
            }
        }
    }
    /// off | listening | heard | paused (why) | unavailable
    @Published private(set) var state = "off"

    let listener = WakeListener()
    private weak var model: AppModel?
    private var loop: Task<Void, Never>?
    private var quietSince = Date()
    private var retryAt = Date.distantPast

    func attach(_ m: AppModel) {
        model = m
        listener.onWake = { [weak self] raw, phrase in self?.wakeHeard(raw: raw, phrase: phrase) }
        listener.onPartial = { [weak self] t in self?.model?.partial = t.isEmpty ? "" : "Hearing speech…" }
        listener.onCommand = { [weak self] cmd, raw in self?.commandHeard(cmd, raw: raw) }
        listener.onError = { [weak self] why in
            guard let self else { return }
            self.retryAt = Date().addingTimeInterval(5)
            self.state = "paused (recogniser error)"
            self.model?.log(["event": "wake_error", "error": why])
        }
        if enabled { startLoop() }
    }

    /// Lets go of the mic now (a talk is starting, or the app is about to speak). It comes back by itself.
    func pause(_ reason: String) {
        quietSince = Date()
        guard listener.running else { return }
        let wasArmed = listener.armed
        listener.stop()
        state = "paused (\(reason))"
        model?.log(["event": "wake_state", "state": "paused", "reason": reason, "dropped_command": wasArmed])
    }

    private func startLoop() {
        guard loop == nil else { return }
        quietSince = Date()
        state = "paused (starting)"
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self else { return }
                self.tick()
            }
        }
    }

    /// Why the wake listener must not run right now, or nil if it may.
    private func blocker(_ m: AppModel) -> String? {
        if !m.ready { return "loading" }
        if SFSpeechRecognizer.authorizationStatus() != .authorized { return "no speech permission" }
        if UIApplication.shared.applicationState == .background { return "in background" }
        if m.listening || m.transcribing || m.conversationActive || m.selfTestRunning { return "talk" }
        if m.thinking || m.looking { return "thinking" }
        if m.speaker.isBusy { return "speaking" }
        return nil
    }

    private func tick() {
        guard enabled, let m = model else { return }
        if let why = blocker(m) {
            if listener.running { pause(why) } else { quietSince = Date() }
            return
        }
        if listener.running {
            if !listener.healthy {               // the route changed (glasses on or off): reopen on the new one
                listener.stop()
                quietSince = Date()
                state = "paused (audio route changed)"
                m.log(["event": "wake_state", "state": "restart", "reason": "audio route changed", "audio": AudioRoute.describe])
            }
            return
        }
        guard Date().timeIntervalSince(quietSince) > 0.8, Date() >= retryAt else { return }
        do {
            try listener.start()
            state = "listening"
            m.log(["event": "wake_state", "state": "listening", "audio": AudioRoute.describe])
        } catch {
            let noRecogniser = error is WakeListener.WakeError
            retryAt = Date().addingTimeInterval(noRecogniser ? 10 : 5)
            state = noRecogniser ? "unavailable" : "paused (mic busy)"
            m.log(["event": "wake_error", "error": error.localizedDescription])
        }
    }

    private func wakeHeard(raw: String, phrase: String) {
        guard let m = model, m.canStart else { return }
        Chime.start()
        state = "heard"
        m.partial = ""
        m.status = "Heard “Bandhu”… go ahead"
        m.log(["event": "wake_heard", "phrase": phrase, "audio": AudioRoute.describe])
    }

    private func commandHeard(_ cmd: String, raw: String) {
        guard let m = model, m.canStart else { return }
        Chime.stop()
        quietSince = Date()
        state = "paused (answering)"
        m.partial = ""
        m.log(["event": "wake_command", "chars": cmd.count, "empty": cmd.isEmpty])
        guard !cmd.isEmpty else {
            m.status = "Heard “Bandhu” but no question. Say it again with your question."
            return
        }
        m.status = "Processing your question…"
        Task { await m.ask(cmd, hint: OneVoiceCore.Text.hasDevanagari(cmd) ? .hi : nil, wakeTranscript: raw) }
    }
}

// MARK: - Chime

/// Short tones through the current output (the glasses when connected): two rising notes when listening
/// starts (tap, hold or wake word), one lower note when it stops. Both under 300 ms.
enum Chime {
    private static var player: AVAudioPlayer?
    private static let up = wav([(880.0, 80), (1318.5, 120)])     // A5 then E6, 200 ms
    private static let down = wav([(587.33, 130)])                 // D5, 130 ms

    static func start() { play(up) }
    static func stop() { play(down) }

    private static func play(_ data: Data) {
        player?.stop()
        player = try? AVAudioPlayer(data: data)
        player?.volume = 0.8
        player?.play()
    }

    private static func wav(_ notes: [(Double, Int)]) -> Data {
        let rate = 22050
        var samples: [Int16] = []
        for (freq, ms) in notes {
            let n = rate * ms / 1000
            for i in 0..<n {
                let t = Double(i) / Double(rate)
                let env = min(1, Double(i) / 200) * min(1, Double(n - i) / 900)   // soft attack and fade
                samples.append(Int16(0.35 * env * sin(2 * .pi * freq * t) * Double(Int16.max)))
            }
        }
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + samples.count * 2)); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(samples.count * 2))
        samples.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
        return d
    }
}

// MARK: - Pocket mode

/// Phone in a pocket, glasses on: the proximity sensor turns the screen off when it is covered, but the
/// app stays in front with the idle timer off, so Gemma keeps the GPU (iOS stops GPU work in the background).
/// On by default while the glasses are connected; the menu toggle overrides that until the app restarts.
@MainActor
final class PocketMode: ObservableObject {
    @Published private(set) var covered = false
    @Published private(set) var choice: Bool?          // the menu toggle; nil = follow the glasses
    @Published private(set) var glassesConnected = false
    var on: Bool { choice ?? glassesConnected }

    private var applied: Bool?
    private var log: (([String: Any]) -> Void)?
    private var bag = Set<AnyCancellable>()

    func attach(glasses: Glasses, log: @escaping ([String: Any]) -> Void) {
        self.log = log
        glasses.$connected.removeDuplicates().sink { [weak self] connected in
            guard let self else { return }
            self.glassesConnected = connected
            self.apply(by: self.applied == nil ? "launch" : connected ? "glasses connected" : "glasses disconnected")
        }.store(in: &bag)
        NotificationCenter.default.publisher(for: UIDevice.proximityStateDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.proximityChanged() }
            .store(in: &bag)
    }

    func set(_ on: Bool) {
        choice = on
        apply(by: "menu")
    }

    private func apply(by: String) {
        let want = on
        guard want != applied else { return }
        applied = want
        UIApplication.shared.isIdleTimerDisabled = true      // kept on either way: the app stays in front
        UIDevice.current.isProximityMonitoringEnabled = want
        if !want { covered = false }
        log?(["event": "pocket_mode", "on": want, "by": by, "glasses": glassesConnected,
              "proximity_monitoring": UIDevice.current.isProximityMonitoringEnabled])
    }

    private func proximityChanged() {
        let c = on && UIDevice.current.proximityState
        guard c != covered else { return }
        covered = c
        UIApplication.shared.isIdleTimerDisabled = true
        log?(["event": "pocket_mode", "on": on, "covered": c, "by": "proximity"])
    }
}

/// Black full-screen cover while the phone is in a pocket, with one tiny status line. Swallows touches.
struct PocketOverlay: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if m.pocket.on && m.pocket.covered {
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()
                Text(line)
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.white.opacity(0.35))
                    .padding(.bottom, 28)
            }
            .contentShape(Rectangle())
            .onTapGesture {}
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            .accessibilityLabel("One Voice pocket mode. \(line)")
        }
    }

    private var line: String {
        var parts = ["One Voice · pocket", m.glasses.connected ? "glasses" : "phone mic"]
        if m.listening { parts.append("listening") }
        else if m.thinking || m.looking { parts.append("thinking") }
        else if m.wake.enabled { parts.append("wake word \(m.wake.state)") }
        return parts.joined(separator: " · ")
    }
}
