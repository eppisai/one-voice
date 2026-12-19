import Foundation
import AVFoundation
import Speech
import os

/// Hold-to-talk speech input. English and Hinglish use Apple's on-device recogniser (en-IN);
/// server recognition is never allowed. The raw audio is kept for Whisper (Hindi).
final class SpeechInput {
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-IN"))
    private var latest = ""
    private var finalCont: CheckedContinuation<String, Never>?
    private var buffers: [AVAudioPCMBuffer] = []
    /// The raw audio of the last press (for Apple's Hindi dictation).
    private(set) var lastBuffers: [AVAudioPCMBuffer] = []
    private var format: AVAudioFormat?
    var onPartial: ((String) -> Void)?

    var onDeviceEnglish: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech && mic
    }

    /// useApple: run the en-IN recogniser live; otherwise only record (for Whisper).
    func start(useApple: Bool) throws {
        latest = ""
        buffers = []
        let e = AVAudioEngine()                  // fresh engine each time: survives Bluetooth format changes
        let input = e.inputNode
        let fmt = input.outputFormat(forBus: 0)
        format = fmt
        if useApple, let recognizer, recognizer.supportsOnDeviceRecognition {
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition = true   // never the server: the audio may contain a PIN
            req.shouldReportPartialResults = true
            req.addsPunctuation = true
            req.contextualStrings = ["PIN", "OTP", "Bengaluru", "Indiranagar", "One Voice", "Hinglish", "mausam", "yaad rakhna"]
            request = req
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                guard let self else { return }
                if let result {
                    self.latest = result.bestTranscription.formattedString
                    self.onPartial?(self.latest)
                    if result.isFinal { self.finalCont?.resume(returning: self.latest); self.finalCont = nil }
                }
                if error != nil { self.finalCont?.resume(returning: self.latest); self.finalCont = nil }
            }
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buf, _ in
            self?.request?.append(buf)
            self?.buffers.append(buf)
        }
        e.prepare()
        try e.start()
        engine = e
    }

    /// Stops recording; returns the Apple transcript (if used) and 16 kHz mono samples.
    func stop() async -> (text: String, samples16k: [Float]) {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        var text = latest
        if let request {
            request.endAudio()
            text = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
                finalCont = c
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    if let fc = self?.finalCont { fc.resume(returning: self?.latest ?? ""); self?.finalCont = nil }
                }
            }
        }
        task?.cancel()
        task = nil
        request = nil
        lastBuffers = buffers
        return (text, resample16k())
    }

    private func resample16k() -> [Float] {
        guard let inFmt = buffers.first?.format,
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else { return [] }
        var out = [Float]()
        for buf in buffers {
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

/// One voice for every route and language. Kokoro v1.0 `hf_alpha` (sid 31), a neural voice that runs
/// on this phone, speaks cloud and phone answers alike, in English, Hinglish and Hindi, so online and
/// offline sound the same. Apple's Lekha (hi-IN) takes over only if the neural voice is missing or fails.
///
/// Streams sentence by sentence: each finished sentence is synthesized on a background queue and
/// queued for playback, so sentence 2 is being made while sentence 1 plays. A long first sentence is
/// started at its first comma, so the first word comes sooner. Nothing here blocks the main thread.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    /// The one voice. hf_alpha is a Hindi-trained Kokoro speaker that also reads English (Indian accent).
    static let kokoroVoice: NeuralTTS.KokoroVoice = .hfAlpha
    /// true sends Devanagari to Piper priyamvada (faster, but a second voice and +80 MB). Default: one voice.
    static let piperForHindi = false

    private let synth = AVSpeechSynthesizer()
    private var buffer = ""
    private var streamSpoke = false            // feed(): something of this reply was already spoken
    /// Apple fallback voice (Lekha). Looked up off the main thread: speechVoices() can block for seconds,
    /// and doing that on the main thread got last night's build killed by the watchdog.
    private(set) var voice: AVSpeechSynthesisVoice?
    private var neural: NeuralTTS?             // main thread only
    private var neuralState = "loading"        // loading | ready | missing
    private var neuralFailures = 0
    private let player = NeuralVoicePlayer()
    private let work = DispatchQueue(label: "onevoice.neural.synth", qos: .userInitiated)
    private var appleAsked: [ObjectIdentifier: Double] = [:]
    var onStartSpeaking: (() -> Void)?
    /// Called on the main thread with one record for the app log (voice used, time to first audio).
    var onLog: (([String: Any]) -> Void)?

    override init() {
        super.init()
        synth.delegate = self
        loadVoices()
    }

    var voiceName: String {
        if neural != nil { return "Kokoro \(Speaker.kokoroVoice.name) (neural, on this phone)" }
        let apple = voice.map { "\($0.name) (\($0.language))" } ?? "system"
        return neuralState == "loading" ? "\(apple), Kokoro loading" : apple
    }

    private var neuralVoiceID: String { "kokoro:\(Speaker.kokoroVoice.name)" }

    // MARK: Loading (background)

    private func loadVoices() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let lekha = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "hi-IN" }
                .max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: "en-IN")
            DispatchQueue.main.async { self?.voice = lekha }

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
        player.stop()
        neural?.cancel()
        synth.stopSpeaking(at: .immediate)
    }

    func say(_ text: String) {
        let clean = Speaker.clean(text)
        guard !clean.isEmpty else { return }
        var (sentences, rest) = Speaker.splitSentences(clean)
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sentences.append(rest) }
        if let first = sentences.first, first.count >= 60, let split = Speaker.firstClause(first, minTail: 20) {
            sentences.replaceSubrange(0...0, with: [split.0, split.1])
        }
        sentences.forEach(speakChunk)
    }

    /// Feed streamed tokens; each finished sentence is spoken immediately.
    func feed(_ token: String) {
        buffer += token
        let (sentences, rest) = Speaker.splitSentences(buffer)
        buffer = rest
        for s in sentences { speakChunk(Speaker.clean(s)); streamSpoke = true }
        // Nothing spoken yet and the first sentence is still coming: start on its first clause.
        if !streamSpoke, let split = Speaker.firstClause(buffer) {
            speakChunk(Speaker.clean(split.0))
            buffer = split.1
            streamSpoke = true
        }
    }

    func flush() {
        let rest = buffer
        buffer = ""
        streamSpoke = false
        say(rest)
    }

    private func speakChunk(_ text: String) {
        let chunk = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard chunk.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        guard let tts = neural, neuralFailures < 3 else { speakApple(chunk); return }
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
                    if tFirst == nil { self.speakApple(chunk) }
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

    /// Lekha, for when the neural voice is missing or failing.
    private func speakApple(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = voice ?? AVSpeechSynthesisVoice(language: "hi-IN")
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
            self.onLog?(["event": "tts", "voice": "apple:\(u.voice?.name ?? "default")", "lang": NeuralTTS.isHindi(u.speechString) ? "hi" : "en",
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
    }
    static var headset: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { [.bluetoothHFP, .bluetoothA2DP, .headphones, .bluetoothLE].contains($0.portType) }
    }
    static var describe: String {
        let r = AVAudioSession.sharedInstance().currentRoute
        return "in: \(r.inputs.first?.portName ?? "-") · out: \(r.outputs.first?.portName ?? "-")"
    }
}
