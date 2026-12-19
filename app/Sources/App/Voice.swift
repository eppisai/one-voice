import Foundation
import AVFoundation
import Speech
import os
import OneVoiceCore

/// Hold-to-talk speech input. English and Hinglish use Apple's on-device recogniser (en-IN);
/// server recognition is never allowed. The raw audio is kept for Whisper (Hindi).
final class SpeechInput {
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-IN"))
    private var latest = ""
    private var finalCont: CheckedContinuation<String, Never>?
    private var finalTimeout: DispatchWorkItem?
    private var recognitionFinished = false
    // A delayed tap always points to its original recording. Closing it takes
    // a snapshot and prevents an append racing endAudio() or the next press.
    private final class Recording {
        private let lock = NSLock()
        private var closed = false
        private var audio: [AVAudioPCMBuffer] = []

        func append(_ buffer: AVAudioPCMBuffer, to request: SFSpeechAudioBufferRecognitionRequest?) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !closed, buffer.frameLength > 0 else { return false }
            request?.append(buffer)
            audio.append(buffer)
            return true
        }

        func close() -> [AVAudioPCMBuffer] {
            lock.lock()
            defer { lock.unlock() }
            closed = true
            let captured = audio
            audio = []
            return captured
        }
    }
    private var recording: Recording?
    /// The raw audio of the last press (for Apple's Hindi dictation).
    private(set) var lastBuffers: [AVAudioPCMBuffer] = []
    private var configObserver: NSObjectProtocol?
    /// Mean segment confidence of the last en-IN result (0...1), for choosing between recognisers.
    private(set) var lastConfidence: Double?
    var onActivity: (() -> Void)?
    var onPartial: ((String) -> Void)?
    var onRouteChangeWhileRecording: (() -> Void)?

    var onDeviceEnglish: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech && mic
    }

    /// useApple: run the en-IN recogniser live; otherwise only record (for Whisper).
    func start(useApple: Bool) throws {
        discard()
        latest = ""
        lastConfidence = nil
        recognitionFinished = false
        let recording = Recording()
        self.recording = recording
        let e = AVAudioEngine()                  // fresh engine each time: survives Bluetooth format changes
        let input = e.inputNode
        if useApple, let recognizer, recognizer.supportsOnDeviceRecognition {
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition = true   // never the server: the audio may contain a PIN
            req.shouldReportPartialResults = true
            req.addsPunctuation = true
            req.contextualStrings = ["PIN", "OTP", "Bengaluru", "Indiranagar", "One Voice", "Hinglish", "mausam", "yaad rakhna", "Mokobara", "backpack", "Safari", "American Tourister", "compare", "capture this"]
            request = req
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.request === req else { return }
                    if let result {
                        self.latest = result.bestTranscription.formattedString
                        let segs = result.bestTranscription.segments.map { Double($0.confidence) }.filter { $0 > 0 }
                        if !segs.isEmpty { self.lastConfidence = segs.reduce(0, +) / Double(segs.count) }
                        self.onPartial?(self.latest)
                    }
                    if result?.isFinal == true || error != nil {
                        self.recognitionFinished = true
                        self.finishRecognition(self.latest)
                    }
                }
            }
        }
        // Hindi uses buffered recognition. Track speech energy locally to time
        // the pause, without treating English recognition as a Hindi transcript.
        let capture = request
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self, weak e] buf, _ in
            guard recording.append(buf, to: capture) else { return }
            if let samples = buf.floatChannelData?[0], buf.frameLength > 0 {
                var energy: Float = 0
                for i in 0..<Int(buf.frameLength) { energy += samples[i] * samples[i] }
                if energy / Float(buf.frameLength) > 0.0001 {
                    DispatchQueue.main.async { [weak self, weak e] in
                        if let e, self?.engine === e { self?.onActivity?() }
                    }
                }
            }
        }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self] _ in
            guard let self, self.engine === e else { return }
            self.stopCapture()
            self.onRouteChangeWhileRecording?()
        }
        engine = e
        e.prepare()
        do { try e.start() } catch { discard(); throw error }
    }

    @discardableResult private func stopCapture() -> [AVAudioPCMBuffer] {
        let captured = recording?.close() ?? []
        recording = nil
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        return captured
    }

    // Results, timeout and cancellation all resolve the same waiter on main.
    private func finishRecognition(_ text: String) {
        finalTimeout?.cancel()
        finalTimeout = nil
        let pending = finalCont
        finalCont = nil
        pending?.resume(returning: text)
    }

    /// Stop immediately without finalizing or submitting the current utterance.
    func discard() {
        stopCapture()
        request = nil
        task?.cancel()
        task = nil
        finishRecognition("")
        lastBuffers = []
    }

    @MainActor func stop(needsSamples: Bool = true) async -> (text: String, samples16k: [Float]) {
        guard recording != nil, !Task.isCancelled else { return ("", []) }
        let captured = stopCapture()
        var text = latest
        if let active = request {
            text = await withTaskCancellationHandler {
                await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
                    finalCont = c
                    if recognitionFinished { finishRecognition(latest); return }
                    let deadline = DispatchWorkItem { [weak self] in
                        guard let self, self.request === active else { return }
                        self.finishRecognition(self.latest)
                    }
                    finalTimeout = deadline
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: deadline)
                    active.endAudio()
                }
            } onCancel: { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.request === active else { return }
                    self.discard()
                }
            }
            // A discard or a fresh press may have won while we were suspended.
            guard request === active else { return ("", []) }
        }
        request = nil
        task?.cancel()
        task = nil
        guard !Task.isCancelled else { return ("", []) }
        lastBuffers = captured
        return (text, needsSamples ? resample16k(captured) : [])
    }

    /// Self-test: on-device en-IN recognition of a WAV file. Returns the text and mean confidence.
    func recognizeFile(_ url: URL) async -> (text: String, confidence: Double?) {
        guard let recognizer, recognizer.supportsOnDeviceRecognition else { return ("", nil) }
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.requiresOnDeviceRecognition = true
        req.addsPunctuation = true
        return await withCheckedContinuation { c in
            var done = false
            recognizer.recognitionTask(with: req) { result, error in
                if done { return }
                if let result, result.isFinal {
                    done = true
                    let segs = result.bestTranscription.segments.map { Double($0.confidence) }.filter { $0 > 0 }
                    c.resume(returning: (result.bestTranscription.formattedString, segs.isEmpty ? nil : segs.reduce(0, +) / Double(segs.count)))
                } else if error != nil { done = true; c.resume(returning: ("", nil)) }
            }
        }
    }

    private func resample16k(_ buffers: [AVAudioPCMBuffer]) -> [Float] {
        guard let inFmt = buffers.first?.format, inFmt.sampleRate > 0,
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else { return [] }
        var out = [Float]()
        for buf in buffers {
            guard buf.format == inFmt else { return [] }
            let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000 / inFmt.sampleRate) + 64
            guard let o = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: cap) else { continue }
            var fed = false
            conv.convert(to: o, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true; status.pointee = .haveData; return buf
            }
            if let ch = o.floatChannelData { out.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: Int(o.frameLength))) }
        }
        return out
    }
}

/// One voice for every route and language, so online and offline sound the same.
/// Now: Apple's Lekha (hi-IN), on this phone, for English, Hinglish and Hindi (`useNeural = false`).
/// Kokoro v1.0 `hf_alpha` is not loaded, which saves about 400 MB and 2–4 s to the first word.
/// With `useNeural = true`: Kokoro speaks, and Lekha takes over only if it is missing or fails.
///
/// Streams sentence by sentence: each finished sentence is synthesized on a background queue and
/// queued for playback, so sentence 2 is being made while sentence 1 plays. A long first sentence is
/// started at its first comma, so the first word comes sooner. Nothing here blocks the main thread.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    /// The one voice. hf_alpha is a Hindi-trained Kokoro speaker that also reads English (Indian accent).
    static let kokoroVoice: NeuralTTS.KokoroVoice = .hfAlpha
    /// true sends Devanagari to Piper priyamvada (faster, but a second voice and +80 MB). Default: one voice.
    static let piperForHindi = false
    /// false: Apple voice only; NeuralTTS (Kokoro) is never loaded. true: the Kokoro neural voice, as before.
    static let useNeural = false

    private let synth = AVSpeechSynthesizer()
    private var buffer = ""
    private var streamSpoke = false            // feed(): something of this reply was already spoken
    /// feed(): this reply turned out to be Hinglish in Latin letters, so its later sentences are spoken from Devanagari too.
    private var streamHinglish = false
    /// Apple voice for Devanagari (the best installed hi-IN voice, Lekha). Looked up off the main thread:
    /// speechVoices() can block for seconds, and doing that on the main thread got last night's build killed by the watchdog.
    private(set) var voice: AVSpeechSynthesisVoice?
    /// Apple voice for Latin text: the same hi-IN voice (one voice), unless an en-IN voice of higher quality is installed.
    private(set) var latinVoice: AVSpeechSynthesisVoice?
    private var neural: NeuralTTS?             // main thread only
    private var neuralState = Speaker.useNeural ? "loading" : "off"   // loading | ready | missing | off
    private var neuralFailures = 0
    private let player = NeuralVoicePlayer()
    private let work = DispatchQueue(label: "onevoice.neural.synth", qos: .userInitiated)
    private var appleAsked: [ObjectIdentifier: Double] = [:]
    var onStartSpeaking: (() -> Void)?
    /// Called on the main thread just before a chunk is handed to a voice (the wake word lets go of the mic).
    var onWillSpeak: (() -> Void)?
    /// Called on the main thread with one record for the app log (voice used, time to first audio).
    var onLog: (([String: Any]) -> Void)?

    override init() {
        super.init()
        synth.delegate = self
        loadVoices()
    }

    var voiceName: String {
        if neural != nil { return "Kokoro \(Speaker.kokoroVoice.name) (neural, on this phone)" }
        func d(_ v: AVSpeechSynthesisVoice) -> String { "\(v.name) (\(v.language), \(Speaker.quality(v)))" }
        var apple = voice.map(d) ?? "system"
        if let l = latinVoice, l.identifier != voice?.identifier { apple += " + \(d(l)) for English" }
        return neuralState == "loading" ? "\(apple), Kokoro loading" : apple
    }

    /// True while something is being said or is queued to be said.
    var isBusy: Bool { !appleAsked.isEmpty || synth.isSpeaking || (neural != nil && !player.isIdle) }

    private var queuedButSilentSince: Double?
    /// A dropped delegate callback must not leave conversation mode waiting forever.
    /// Require five continuous seconds of silence. Never reopen over active speech.
    func recoverDroppedUtterance() {
        guard !appleAsked.isEmpty, !synth.isSpeaking, !synth.isPaused else {
            queuedButSilentSince = nil
            return
        }
        guard let start = queuedButSilentSince else { queuedButSilentSince = Speaker.now; return }
        guard Speaker.now - start >= 5 else { return }
        synth.stopSpeaking(at: .immediate)
        appleAsked.removeAll()
        queuedButSilentSince = nil
        onLog?(["event": "tts_dropped_utterance"])
    }

    private var neuralVoiceID: String { "kokoro:\(Speaker.kokoroVoice.name)" }

    // MARK: Loading (background)

    private func loadVoices() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let picked = Speaker.pickAppleVoices()
            let lekha = picked.hindi
            DispatchQueue.main.async {
                guard let self else { return }
                self.voice = picked.hindi
                self.latinVoice = picked.latin
                self.onLog?(["event": "voices_installed", "voices": picked.installed,
                             "hindi_voice": picked.hindi?.identifier ?? "none", "latin_voice": picked.latin?.identifier ?? "none",
                             "one_voice": picked.hindi?.identifier == picked.latin?.identifier])
            }
            guard Speaker.useNeural else {           // Apple voice only: Kokoro stays unloaded
                DispatchQueue.main.async {
                    guard let self else { return }
                    var rec: [String: Any] = ["event": "tts_loaded", "ok": lekha != nil, "voice": self.voiceName, "neural": false]
                    rec.merge(Speaker.memory()) { a, _ in a }
                    self.onLog?(rec)
                }
                return
            }

            let t0 = Speaker.now
            let tts = NeuralTTS.loadFromDocuments(withPiperHindi: Speaker.piperForHindi)
            let loadS = Speaker.now - t0
            var warmS = 0.0
            if let tts {
                tts.englishVoice = Speaker.kokoroVoice
                tts.hindiVoice = Speaker.kokoroVoice
                let t1 = Speaker.now
                tts.warmUp()
                warmS = Speaker.now - t1
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.neural = tts
                self.neuralState = tts == nil ? "missing" : "ready"
                var rec: [String: Any] = ["event": "tts_loaded", "ok": tts != nil, "voice": self.voiceName,
                                          "load_s": Speaker.round2(loadS), "warmup_s": Speaker.round2(warmS)]
                rec.merge(Speaker.memory()) { a, _ in a }
                if let tts { rec["hindi_engine"] = tts.hindiEngine }
                else { rec["missing"] = "Documents/tts/\(NeuralTTS.kokoroFolder)" }
                self.onLog?(rec)
            }
        }
    }

    // MARK: Speaking (main thread)

    func stop() {
        buffer = ""
        streamSpoke = false
        streamHinglish = false
        queuedButSilentSince = nil
        player.stop()
        neural?.cancel()
        synth.stopSpeaking(at: .immediate)
        appleAsked.removeAll()
    }

    func say(_ text: String) {
        streamHinglish = false      // a whole reply: decided on its own text, never on an earlier stream
        say(text, hinglish: false)
    }

    /// `hinglish`: the reply this text ends was already found to be Hinglish (flush after feed).
    private func say(_ text: String, hinglish: Bool) {
        let clean = Speaker.clean(text)
        guard !clean.isEmpty else { return }
        let hg = hinglish || HinglishSpeech.isLatinHinglish(clean)
        var (sentences, rest) = Speaker.splitSentences(clean)
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sentences.append(rest) }
        if let first = sentences.first, first.count >= 60, let split = Speaker.firstClause(first, minTail: 20) {
            sentences.replaceSubrange(0...0, with: [split.0, split.1])
        }
        sentences.forEach { speakChunk($0, hinglish: hg) }
    }

    /// Feed streamed tokens; each finished sentence is spoken immediately.
    func feed(_ token: String) {
        buffer += token
        let (sentences, rest) = Speaker.splitSentences(buffer)
        buffer = rest
        for s in sentences {
            let c = Speaker.clean(s)
            if HinglishSpeech.isLatinHinglish(c) { streamHinglish = true }
            speakChunk(c, hinglish: streamHinglish)
            streamSpoke = true
        }
        // Nothing spoken yet and the first sentence is still coming: start on its first clause.
        if !streamSpoke, let split = Speaker.firstClause(buffer) {
            let c = Speaker.clean(split.0)
            if HinglishSpeech.isLatinHinglish(c) { streamHinglish = true }
            speakChunk(c, hinglish: streamHinglish)
            buffer = split.1
            streamSpoke = true
        }
    }

    func flush() {
        let rest = buffer
        let hinglish = streamHinglish
        buffer = ""
        streamSpoke = false
        streamHinglish = false
        say(rest, hinglish: hinglish)
    }

    /// `hinglish`: the Apple hi-IN voice gets a Devanagari copy of the Hindi words (HinglishSpeech); the screen keeps Latin.
    private func speakChunk(_ text: String, hinglish: Bool) {
        let chunk = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard chunk.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        onWillSpeak?()
        let appleText = hinglish && !Text.hasDevanagari(chunk) ? HinglishSpeech.spoken(chunk) : chunk
        guard let tts = neural, neuralFailures < 3 else { speakApple(appleText); return }
        let hindi = NeuralTTS.isHindi(chunk)
        let voiceID = hindi && tts.hindiEngine == "piper" ? "piper:priyamvada" : neuralVoiceID
        let g = player.generation
        let tAsk = Speaker.now
        work.async { [weak self] in
            guard let self, self.player.isCurrent(g) else { return }
            let tStart = Speaker.now
            let wasIdle = self.player.isIdle
            var tFirst: Double?
            var engineFailed = false
            var made = 0
            var rate = tts.sampleRate
            let n = tts.synthesize(chunk, hindi: hindi) { samples, r in
                guard self.player.isCurrent(g) else { return false }
                guard self.player.enqueue(samples, sampleRate: r, generation: g) else { engineFailed = true; return false }
                if tFirst == nil {
                    tFirst = Speaker.now
                    DispatchQueue.main.async { if self.player.isCurrent(g) { self.onStartSpeaking?() } }
                }
                made += samples.count
                rate = r
                return true
            }
            let tEnd = Speaker.now
            DispatchQueue.main.async {
                guard self.player.isCurrent(g) else { return }      // stopped: nothing to report
                if n == nil || engineFailed || tFirst == nil {
                    self.neuralFailures += 1
                    self.onLog?(["event": "tts_fallback", "voice": voiceID, "lang": hindi ? "hi" : "en",
                                 "reason": engineFailed ? "audio_engine" : "synthesis", "failures": self.neuralFailures])
                    if tFirst == nil { self.speakApple(appleText) }
                    return
                }
                self.neuralFailures = 0
                let audioS = Double(made) / Double(max(rate, 1))
                self.onLog?(["event": "tts", "voice": voiceID, "lang": hindi ? "hi" : "en", "chars": chunk.count,
                             "first_audio_ms": Speaker.ms(tFirst! - tAsk), "queue_ms": Speaker.ms(tStart - tAsk),
                             "synth_ms": Speaker.ms(tEnd - tStart), "audio_ms": Speaker.ms(audioS),
                             "rtf": audioS > 0 ? Speaker.round2((tEnd - tStart) / audioS) : -1, "was_idle": wasIdle])
            }
        }
    }

    /// Best quality installed Apple voices, chosen off the main thread. Devanagari: the best hi-IN voice
    /// (premium, then enhanced, then default; Lekha on a tie). Latin text: always the same voice, so it stays one
    /// voice on every route and language (an en-IN voice is never chosen). Also lists every installed
    /// hi-IN and en-* voice for the log, to show whether a better one can be downloaded in Settings.
    static func pickAppleVoices() -> (hindi: AVSpeechSynthesisVoice?, latin: AVSpeechSynthesisVoice?, installed: [[String: Any]]) {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let usable = all.filter { !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice) }
        func best(_ lang: String) -> AVSpeechSynthesisVoice? {
            usable.filter { $0.language == lang }.max {
                ($0.quality.rawValue, $0.name.hasPrefix("Lekha") ? 1 : 0, $1.name) < ($1.quality.rawValue, $1.name.hasPrefix("Lekha") ? 1 : 0, $0.name)
            }
        }
        let hi = best("hi-IN"), en = best("en-IN")
        let hindi = hi ?? en ?? AVSpeechSynthesisVoice(language: "hi-IN")
        let latin = hindi   // one personality: the same voice reads Hindi, Hinglish and English (pinned for the demo)
        _ = en
        let installed: [[String: Any]] = all
            .filter { $0.language == "hi-IN" || $0.language.hasPrefix("en-") }
            .sorted { ($0.language, -$0.quality.rawValue, $0.name) < ($1.language, -$1.quality.rawValue, $1.name) }
            .map { ["name": $0.name, "language": $0.language, "quality": quality($0), "identifier": $0.identifier] }
        return (hindi, latin, installed)
    }

    static func quality(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality {
        case .premium: return "premium"
        case .enhanced: return "enhanced"
        default: return "default"
        }
    }

    /// Apple's voice: every route and language while `useNeural` is false; otherwise the fallback.
    private func speakApple(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = (NeuralTTS.isHindi(text) ? voice : latinVoice ?? voice) ?? AVSpeechSynthesisVoice(language: "hi-IN")
        u.rate = 0.52
        u.preUtteranceDelay = 0
        appleAsked[ObjectIdentifier(u)] = Speaker.now
        synth.speak(u)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        onStartSpeaking?()
        let asked = appleAsked.removeValue(forKey: ObjectIdentifier(u))
        DispatchQueue.main.async { [weak self] in
            guard let self, let asked else { return }
            self.onLog?(["event": "tts", "voice": "apple:\(u.voice?.name ?? "default")", "voice_lang": u.voice?.language ?? "-",
                         "quality": u.voice.map(Speaker.quality) ?? "-", "lang": NeuralTTS.isHindi(u.speechString) ? "hi" : "en",
                         "chars": u.speechString.count, "first_audio_ms": Speaker.ms(Speaker.now - asked)])
        }
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        appleAsked.removeValue(forKey: ObjectIdentifier(u))
    }

    // MARK: Text

    /// Strips markdown and spells out symbols the voices would misread.
    static func clean(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "•", with: "")
        t = t.replacingOccurrences(of: "[*#`]+", with: "", options: .regularExpression)
        let hindi = NeuralTTS.isHindi(t)
        t = t.replacingOccurrences(of: "(?:₹|\\bRs\\.?)\\s?([0-9][0-9,]*(?:\\.[0-9]+)?)", with: hindi ? "$1 रुपये" : "$1 rupees", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s?°\\s?C\\b", with: hindi ? " डिग्री" : " degrees", options: .regularExpression)
        if hindi { t = t.replacingOccurrences(of: "%", with: " प्रतिशत") }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let abbreviations: Set<String> = ["Dr", "Mr", "Mrs", "Ms", "St", "Rs", "vs", "No", "approx"]

    /// Complete sentences in `text`, and the unfinished rest. A sentence ends at । or a newline, or at
    /// . ! ? followed by a space, so "25.5" and "Dr. Rao" stay whole.
    static func splitSentences(_ text: String) -> ([String], String) {
        var out: [String] = []
        var start = text.startIndex
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            let next = text.index(after: i)
            var boundary = c == "।" || c == "॥" || c == "\n"
            if !boundary, ".!?".contains(c), next < text.endIndex, text[next].isWhitespace {
                boundary = true
                if c == "." {
                    let word = text[start..<i].split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
                    if abbreviations.contains(word) { boundary = false }
                }
            }
            if boundary {
                let s = text[start..<next].trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { out.append(s) }
                start = next
            }
            i = next
        }
        return (out, String(text[start...]))
    }

    /// Splits at the first ", " (or ; :) that has at least 20 characters before it and `minTail` after.
    static func firstClause(_ text: String, minTail: Int = 0) -> (String, String)? {
        var count = 0
        var i = text.startIndex
        while i < text.endIndex {
            let next = text.index(after: i)
            count += 1
            if count >= 20, ",;:".contains(text[i]), next < text.endIndex, text[next].isWhitespace {
                let tail = String(text[next...])
                guard tail.trimmingCharacters(in: .whitespacesAndNewlines).count >= minTail else { return nil }
                return (String(text[..<next]), tail)
            }
            i = next
        }
        return nil
    }

    // MARK: Helpers

    static var now: Double { ProcessInfo.processInfo.systemUptime }
    static func ms(_ s: Double) -> Int { Int((s * 1000).rounded()) }
    static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    /// App memory footprint and what iOS still allows before it kills the app (Gemma + Kokoro check).
    static func memory() -> [String: Any] {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        var rec: [String: Any] = ["avail_mb": Int(os_proc_available_memory() / 1_048_576)]
        if kr == KERN_SUCCESS { rec["footprint_mb"] = Int(info.phys_footprint / 1_048_576) }
        return rec
    }
}

enum AudioRoute {
    static func configure() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .defaultToSpeaker])
        try? s.setActive(true)
        preferGlasses()
    }

    /// Select only a recognizable glasses headset. Leave other Bluetooth devices alone.
    @discardableResult static func preferGlasses() -> Bool {
        let audio = AVAudioSession.sharedInstance()
        guard let port = audio.availableInputs?.first(where: {
            guard $0.portType == .bluetoothHFP else { return false }
            let label = $0.portName.lowercased().filter(\.isLetter)
            return label.hasPrefix("rbmeta") || label.contains("rayban")
        }), !audio.currentRoute.inputs.contains(where: { $0.uid == port.uid }),
               audio.preferredInput?.uid != port.uid else { return false }
        do { try audio.setPreferredInput(port); return true } catch { return false }
    }
    static var headset: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { [.bluetoothHFP, .bluetoothA2DP, .headphones, .bluetoothLE].contains($0.portType) }
    }
    static var describe: String {
        let r = AVAudioSession.sharedInstance().currentRoute
        return "in: \(r.inputs.first?.portName ?? "-") · out: \(r.outputs.first?.portName ?? "-")"
    }
}
