// whisper-check: load a local WhisperKit model with downloads disabled and transcribe WAV clips.
// Usage: whisper-check <modelFolder> <tokenizerFolder> <clip.wav>[:lang] ...
//   lang suffix forces a language (hi / en); without it the language is auto-detected.
import Foundation
import WhisperKit

let args = CommandLine.arguments
guard args.count >= 4 else {
    print("usage: whisper-check <modelFolder> <tokenizerFolder> <clip.wav>[:lang] ...")
    exit(2)
}
let modelFolder = URL(fileURLWithPath: args[1])
let tokenizerFolder = URL(fileURLWithPath: args[2])

func now() -> Double { Date().timeIntervalSince1970 }

let t0 = now()
let stt = try await WhisperTranscriber(modelFolder: modelFolder, tokenizerFolder: tokenizerFolder)
print(String(format: "MODEL %@  load %.2fs", modelFolder.lastPathComponent, now() - t0))

for spec in args.dropFirst(3) {
    let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
    let path = parts[0]
    let forced = parts.count > 1 ? parts[1] : nil
    let samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: path) // 16 kHz mono float
    let dur = Double(samples.count) / 16_000
    // run twice: first includes any lazy warm-up, second is the steady-state latency
    var times: [Double] = []
    var out = (text: "", language: "")
    for _ in 0..<2 {
        let t = now()
        out = try await stt.transcribe(samples: samples, sampleRate: 16_000, language: forced)
        times.append(now() - t)
    }
    print(String(format: "CLIP %@ (%.1fs audio) forced=%@  lang=%@  t1=%.2fs t2=%.2fs",
                 (path as NSString).lastPathComponent, dur, forced ?? "auto", out.language, times[0], times[1]))
    print("  TEXT: \(out.text)")
}
