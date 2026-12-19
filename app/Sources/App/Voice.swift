import Foundation
import AVFoundation
import Speech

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

/// One voice for every route and language: the same on-device synthesiser speaks cloud and
/// phone answers, in English, Hinglish and Hindi. Speaks sentence by sentence as text streams in.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var buffer = ""
    private(set) var voice: AVSpeechSynthesisVoice?
    var onStartSpeaking: (() -> Void)?

    override init() {
        super.init()
        synth.delegate = self
        // Lekha (hi-IN) reads Hindi, Hinglish and English, so the personality never changes.
        let all = AVSpeechSynthesisVoice.speechVoices()
        voice = all.filter { $0.language == "hi-IN" }.max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: "en-IN")
    }

    var voiceName: String { voice.map { "\($0.name) (\($0.language))" } ?? "system" }

    func stop() { synth.stopSpeaking(at: .immediate); buffer = "" }

    func say(_ text: String) {
        let clean = text.replacingOccurrences(of: "•", with: "")
        guard !clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let u = AVSpeechUtterance(string: clean)
        u.voice = voice
        u.rate = 0.52
        u.preUtteranceDelay = 0
        synth.speak(u)
    }

    /// Feed streamed tokens; each finished sentence is spoken immediately.
    func feed(_ token: String) {
        buffer += token
        while let r = buffer.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?।\n")) {
            let sentence = String(buffer[..<r.upperBound])
            buffer = String(buffer[r.upperBound...])
            say(sentence)
        }
    }

    func flush() { say(buffer); buffer = "" }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { onStartSpeaking?() }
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
