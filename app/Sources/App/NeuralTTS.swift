// NeuralTTS.swift
// On-device neural voice for One Voice. Adapted from our prep-night prototype,
// which ran on this iPhone next to Gemma.
//
//   Voice:   Kokoro v1.0 int8 (kokoro-int8-multi-lang-v1_0), 24 kHz, speaker hf_alpha (sid 31).
//            One Hindi-trained Kokoro speaker reads English and Hinglish (espeak-ng en-us phonemes)
//            and Devanagari Hindi (espeak-ng hi phonemes), so the personality never changes.
//   Option:  Piper hi_IN priyamvada (VITS, 22.05 kHz) for Hindi, loaded only if asked for.
//
// Runtime: sherpa-onnx 1.13.8 (SherpaOnnxC.xcframework; ONNX Runtime and espeak-ng are linked
// inside it). Use 1.13.x, not 2.x: 2.0 removed espeak-ng, which Devanagari needs.
//
// Models live in the app's Documents/tts/ (already on the phone: same bundle id, same container):
//   tts/kokoro-int8-multi-lang-v1_0/{model.int8.onnx, voices.bin, tokens.txt}
//   tts/vits-piper-hi_IN-priyamvada-medium-int8/   (optional)
//   tts/espeak-ng-data/                             (shared)
//
// Threading: init and synthesize block; call them off the main thread. Calls are serialized.

import AVFoundation
import Accelerate
import Foundation
import SherpaOnnxC

final class NeuralTTS {

  // MARK: Settings

  /// Kokoro v1.0 speaker IDs (sid), read from the model's own metadata (speaker2id).
  enum KokoroVoice: Int32 {
    case afHeart = 3  // US female, Kokoro's top-graded English voice
    case amMichael = 16  // US male
    case bfEmma = 21  // UK female
    case hfAlpha = 31  // Hindi female. One Voice's voice.
    case hfBeta = 32  // Hindi female
    case hmOmega = 33  // Hindi male
    case hmPsi = 34  // Hindi male

    var name: String {
      switch self {
      case .afHeart: return "af_heart"
      case .amMichael: return "am_michael"
      case .bfEmma: return "bf_emma"
      case .hfAlpha: return "hf_alpha"
      case .hfBeta: return "hf_beta"
      case .hmOmega: return "hm_omega"
      case .hmPsi: return "hm_psi"
      }
    }
  }

  /// Kokoro speaker for Latin-script text (English, Hinglish).
  var englishVoice: KokoroVoice = .hfAlpha
  /// Kokoro speaker for Devanagari text, when Piper is not loaded.
  var hindiVoice: KokoroVoice = .hfAlpha
  /// 1.0 is normal. Above 1 is faster.
  var speed: Float = 1.0

  /// Each sentence is scaled so its peak is this value (at most 3x gain): Kokoro peaks around
  /// 0.3-0.5 raw, which is quieter than the system voice. nil returns raw model output.
  var outputPeak: Float? = 0.85

  /// Units read out after a number ("5mg", "5 mg"). espeak-ng reads "mg" as "em gee". Only
  /// after a digit, so "MG Road" stays a road.
  var units: [String: String] = [
    "mg": "milligrams",
    "mcg": "micrograms",
    "ml": "millilitres",
    "km": "kilometres",
  ]
  /// English respellings applied before synthesis (whole words, exact case). Devanagari text is
  /// not changed.
  var pronunciations: [String: String] = [
    "OTP": "O T P",
    "UPI": "U P I",
  ]

  static let numThreads: Int32 = 2

  // MARK: State

  private let kokoro: OpaquePointer  // const SherpaOnnxOfflineTts *
  private let piper: OpaquePointer?
  private let lock = NSLock()
  private let cancelFlag = AtomicFlag()

  let sampleRate: Int
  /// "kokoro" or "piper": which engine speaks Devanagari.
  var hindiEngine: String { piper == nil ? "kokoro" : "piper" }

  // MARK: Init

  /// - Parameters:
  ///   - kokoroDir: folder with `model.int8.onnx` (or `model.onnx`), `voices.bin`, `tokens.txt`.
  ///   - piperHindiDir: optional Piper folder; nil means Kokoro speaks Hindi too.
  ///   `espeak-ng-data/` may be inside each model folder or shared in the parent folder.
  init?(kokoroDir: URL, piperHindiDir: URL?) {
    guard let k = NeuralTTS.makeKokoro(dir: kokoroDir) else { return nil }
    kokoro = k
    sampleRate = Int(SherpaOnnxOfflineTtsSampleRate(k))
    piper = piperHindiDir.flatMap { NeuralTTS.makePiper(dir: $0) }
  }

  deinit {
    SherpaOnnxDestroyOfflineTts(kokoro)
    if let piper { SherpaOnnxDestroyOfflineTts(piper) }
  }

  /// Documents/tts
  static var documentsModelRoot: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("tts", isDirectory: true)
  }

  static let kokoroFolder = "kokoro-int8-multi-lang-v1_0"
  static let piperHindiFolder = "vits-piper-hi_IN-priyamvada-medium-int8"

  /// Loads Documents/tts/kokoro-int8-multi-lang-v1_0 (and Piper if `withPiperHindi`). Blocks.
  static func loadFromDocuments(withPiperHindi: Bool = false) -> NeuralTTS? {
    let root = documentsModelRoot
    return NeuralTTS(
      kokoroDir: root.appendingPathComponent(kokoroFolder, isDirectory: true),
      piperHindiDir: withPiperHindi ? root.appendingPathComponent(piperHindiFolder, isDirectory: true) : nil)
  }

  /// Hindi when Devanagari letters outnumber Latin ones, so "आपकी BP की दवा" is Hindi and a
  /// Hinglish sentence with one Devanagari word stays on English phonemes.
  static func isHindi(_ text: String) -> Bool {
    var deva = 0
    var latin = 0
    for s in text.unicodeScalars {
      if (0x0900...0x097F).contains(s.value) { deva += 1 } else if s.properties.isAlphabetic && s.isASCII { latin += 1 }
    }
    return deva > 0 && deva >= latin
  }

  // MARK: Synthesis

  /// Synthesizes the whole text and returns it. Blocks.
  func synthesize(_ text: String, hindi: Bool) -> (samples: [Float], sampleRate: Int)? {
    var all: [Float] = []
    var rate = sampleRate
    guard synthesize(text, hindi: hindi, onChunk: { chunk, r in all += chunk; rate = r; return true }) != nil
    else { return nil }
    return (all, rate)
  }

  /// Synthesizes `text` and calls `onChunk` with each sentence's samples as soon as it is ready.
  /// Return false from `onChunk` to stop early. Returns the number of samples made, or nil if
  /// the model produced nothing. Blocks.
  @discardableResult
  func synthesize(_ text: String, hindi: Bool, onChunk: @escaping ([Float], Int) -> Bool) -> Int? {
    var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    lock.lock()
    defer { lock.unlock() }
    cancelFlag.set(false)
    if !hindi { trimmed = respell(trimmed) }

    let tts: OpaquePointer
    var sid: Int32 = 0
    var extra = "{}"
    if hindi, let piper {
      tts = piper
    } else if hindi {
      tts = kokoro  // Kokoro reading Devanagari through espeak-ng's Hindi rules
      sid = hindiVoice.rawValue
      extra = #"{"lang":"hi"}"#
    } else {
      tts = kokoro
      sid = englishVoice.rawValue
    }
    let rate = Int(SherpaOnnxOfflineTtsSampleRate(tts))

    let strings = CStrings()
    var gen = SherpaOnnxGenerationConfig()
    gen.sid = sid
    gen.speed = speed
    gen.silence_scale = 0.2
    gen.reference_text = strings.c("")
    gen.extra = strings.c(extra)
    gen.num_steps = 1

    let sink = ChunkSink(rate: rate, peak: outputPeak, cancel: cancelFlag, onChunk: onChunk)
    let arg = Unmanaged.passRetained(sink).toOpaque()
    defer { Unmanaged<ChunkSink>.fromOpaque(arg).release() }

    let callback: SherpaOnnxGeneratedAudioProgressCallbackWithArg = { samples, n, _, arg in
      guard let arg else { return 1 }
      let sink = Unmanaged<ChunkSink>.fromOpaque(arg).takeUnretainedValue()
      if sink.cancel.get() { return 0 }
      guard let samples, n > 0 else { return 1 }
      let chunk = Array(UnsafeBufferPointer(start: samples, count: Int(n)))
      return sink.onChunk(NeuralTTS.leveled(chunk, peak: sink.peak), sink.rate) ? 1 : 0
    }

    let audio = withUnsafePointer(to: &gen) { genPtr in
      SherpaOnnxOfflineTtsGenerateWithConfig(tts, strings.c(trimmed), genPtr, callback, arg)
    }
    guard let audio else { return nil }
    defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio) }
    let n = Int(audio.pointee.n)
    return n > 0 ? n : nil
  }

  private func respell(_ text: String) -> String {
    var t = text
    for (unit, say) in units {
      t = t.replacingOccurrences(
        of: "(\\d)\\s?" + NSRegularExpression.escapedPattern(for: unit) + "(?!\\p{L})",
        with: "$1 " + NSRegularExpression.escapedTemplate(for: say), options: [.regularExpression])
    }
    for (word, say) in pronunciations {
      let pattern = "(?<!\\p{L})" + NSRegularExpression.escapedPattern(for: word) + "(?!\\p{L})"
      t = t.replacingOccurrences(
        of: pattern, with: NSRegularExpression.escapedTemplate(for: say), options: [.regularExpression])
    }
    return t
  }

  private static func leveled(_ x: [Float], peak target: Float?) -> [Float] {
    guard let target, !x.isEmpty else { return x }
    let peak = vDSP.maximumMagnitude(x)
    guard peak > 0.001 else { return x }
    let gain = min(target / peak, 3)
    return abs(gain - 1) < 0.02 ? x : vDSP.multiply(gain, x)
  }

  /// Stops a synthesis running on another thread at the next sentence boundary.
  func cancel() { cancelFlag.set(true) }

  /// One short synthesis per language, so the first real reply doesn't pay for warm-up
  /// (first-call allocations and espeak-ng's Hindi dictionary).
  func warmUp() {
    _ = synthesize("Okay.", hindi: false)
    _ = synthesize("ठीक है।", hindi: true)
  }

  // MARK: Model loading

  private static func makeKokoro(dir: URL) -> OpaquePointer? {
    let fm = FileManager.default
    let model = ["model.int8.onnx", "model.onnx"].map { dir.appendingPathComponent($0) }
      .first { fm.fileExists(atPath: $0.path) }
    let voices = dir.appendingPathComponent("voices.bin")
    let tokens = dir.appendingPathComponent("tokens.txt")
    guard let model, let espeak = espeakDir(for: dir),
      fm.fileExists(atPath: voices.path), fm.fileExists(atPath: tokens.path)
    else {
      NSLog("NeuralTTS: Kokoro files missing in \(dir.path)")
      return nil
    }
    let s = CStrings()
    var cfg = SherpaOnnxOfflineTtsConfig()
    cfg.model.kokoro.model = s.c(model.path)
    cfg.model.kokoro.voices = s.c(voices.path)
    cfg.model.kokoro.tokens = s.c(tokens.path)
    cfg.model.kokoro.data_dir = s.c(espeak.path)
    cfg.model.kokoro.dict_dir = s.c("")
    // Latin text goes through espeak-ng en-us (what 1.13.8 does with lexicon-us-en.txt anyway);
    // Devanagari switches to espeak-ng hi per call via extra {"lang":"hi"}.
    cfg.model.kokoro.lexicon = s.c("")
    cfg.model.kokoro.lang = s.c("en-us")
    cfg.model.kokoro.length_scale = 1.0
    return create(&cfg, strings: s)
  }

  private static func makePiper(dir: URL) -> OpaquePointer? {
    let fm = FileManager.default
    let files = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
    let tokens = dir.appendingPathComponent("tokens.txt")
    guard let onnx = files.filter({ $0.hasSuffix(".onnx") }).sorted().first,
      let espeak = espeakDir(for: dir), fm.fileExists(atPath: tokens.path)
    else {
      NSLog("NeuralTTS: Piper files missing in \(dir.path)")
      return nil
    }
    let s = CStrings()
    var cfg = SherpaOnnxOfflineTtsConfig()
    cfg.model.vits.model = s.c(dir.appendingPathComponent(onnx).path)
    cfg.model.vits.tokens = s.c(tokens.path)
    cfg.model.vits.lexicon = s.c("")
    cfg.model.vits.data_dir = s.c(espeak.path)
    cfg.model.vits.dict_dir = s.c("")
    cfg.model.vits.noise_scale = 0.667
    cfg.model.vits.noise_scale_w = 0.8
    cfg.model.vits.length_scale = 1.0
    return create(&cfg, strings: s)
  }

  private static func create(_ cfg: inout SherpaOnnxOfflineTtsConfig, strings s: CStrings)
    -> OpaquePointer?
  {
    cfg.model.num_threads = numThreads
    cfg.model.debug = 0
    cfg.model.provider = s.c("cpu")
    cfg.rule_fsts = s.c("")
    cfg.rule_fars = s.c("")
    cfg.max_num_sentences = 1  // one sentence per callback, so playback starts early
    cfg.silence_scale = 0.2
    // Every other pointer in the struct stays NULL; the C API reads NULL as "".
    return withExtendedLifetime(s) { withUnsafePointer(to: &cfg) { SherpaOnnxCreateOfflineTts($0) } }
  }

  /// `espeak-ng-data` inside the model folder, or a shared one next to it.
  private static func espeakDir(for dir: URL) -> URL? {
    let candidates = [
      dir.appendingPathComponent("espeak-ng-data", isDirectory: true),
      dir.deletingLastPathComponent().appendingPathComponent("espeak-ng-data", isDirectory: true),
    ]
    return candidates.first {
      FileManager.default.fileExists(atPath: $0.appendingPathComponent("phontab").path)
    }
  }
}

// MARK: - Playback

/// Plays NeuralTTS chunks back to back through one AVAudioEngine, on whatever route the app's
/// AVAudioSession uses (speaker, AirPods, Ray-Ban Meta over Bluetooth). Never changes the session.
///
/// Chunks queue up in order: sentence 2 is scheduled while sentence 1 plays, so there is no gap.
/// `stop()` drops everything queued. A `generation` number lets callers on other threads tell
/// whether their utterance was stopped. Nothing here blocks the main thread.
final class NeuralVoicePlayer {
  private let engine = AVAudioEngine()
  private let node = AVAudioPlayerNode()
  private let q = DispatchQueue(label: "onevoice.neural.player", qos: .userInitiated)
  private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
  private var connected = false  // q only
  private var pending = 0  // buffers scheduled and not yet played; q only
  private var observer: NSObjectProtocol?

  private let genLock = NSLock()
  private var gen = 0

  init() {
    engine.attach(node)
    // The engine stops itself when the route or format changes (glasses connect, mic starts).
    // Reconnect and restart on the next chunk.
    observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { [weak self] _ in
      self?.q.async {
        self?.connected = false
        self?.pending = 0
      }
    }
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  /// The current utterance generation. Bumped by `stop()`.
  var generation: Int {
    genLock.lock()
    defer { genLock.unlock() }
    return gen
  }

  func isCurrent(_ g: Int) -> Bool { generation == g }

  /// True when nothing is queued or playing. Call off the main thread.
  var isIdle: Bool { q.sync { pending == 0 } }

  /// Queues one chunk. Returns false if the audio engine could not start (caller falls back to
  /// the system voice). A chunk from a stopped generation is dropped and returns true.
  func enqueue(_ samples: [Float], sampleRate: Int, generation g: Int) -> Bool {
    let mono = sampleRate == 24000 ? samples : NeuralVoicePlayer.resample(samples, from: sampleRate, to: 24000)
    return q.sync {
      guard isCurrent(g) else { return true }
      guard !mono.isEmpty else { return true }
      guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(mono.count))
      else { return false }
      buf.frameLength = AVAudioFrameCount(mono.count)
      mono.withUnsafeBufferPointer { src in
        buf.floatChannelData![0].update(from: src.baseAddress!, count: mono.count)
      }
      if !connected || !engine.isRunning {
        node.stop()
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        connected = true
        engine.prepare()
        do {
          try engine.start()
        } catch {
          NSLog("NeuralVoicePlayer: engine start failed: \(error)")
          connected = false
          return false
        }
      }
      pending += 1
      node.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
        self?.q.async {
          guard let self, self.isCurrent(g), self.pending > 0 else { return }
          self.pending -= 1
        }
      }
      if !node.isPlaying { node.play() }
      return true
    }
  }

  /// Stops playback now and drops everything queued. Returns at once.
  func stop() {
    genLock.lock()
    gen += 1
    genLock.unlock()
    q.async {
      self.pending = 0
      self.node.stop()
    }
  }

  /// Linear resampling (Piper 22.05 kHz -> 24 kHz). Plenty for speech.
  private static func resample(_ x: [Float], from: Int, to: Int) -> [Float] {
    guard from > 0, to > 0, x.count > 1 else { return x }
    let n = Int(Double(x.count) * Double(to) / Double(from))
    let step = Double(from) / Double(to)
    var out = [Float](repeating: 0, count: n)
    for i in 0..<n {
      let p = Double(i) * step
      let j = min(Int(p), x.count - 2)
      let f = Float(p - Double(j))
      out[i] = x[j] * (1 - f) + x[j + 1] * f
    }
    return out
  }
}

// MARK: - Helpers

/// strdup'ed C strings that stay valid until this object is released.
private final class CStrings {
  private var pointers: [UnsafeMutablePointer<CChar>] = []
  func c(_ s: String) -> UnsafePointer<CChar> {
    let p = strdup(s)!
    pointers.append(p)
    return UnsafePointer(p)
  }
  deinit { pointers.forEach { free($0) } }
}

private final class ChunkSink {
  let rate: Int
  let peak: Float?
  let cancel: AtomicFlag
  let onChunk: ([Float], Int) -> Bool
  init(rate: Int, peak: Float?, cancel: AtomicFlag, onChunk: @escaping ([Float], Int) -> Bool) {
    self.rate = rate
    self.peak = peak
    self.cancel = cancel
    self.onChunk = onChunk
  }
}

private final class AtomicFlag {
  private let lock = NSLock()
  private var value = false
  func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
  func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}
