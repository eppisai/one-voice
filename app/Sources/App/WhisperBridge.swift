import Foundation
import AVFoundation
import WhisperKit
import OneVoiceCore

/// Offline Hindi (and Hinglish) speech: Whisper large-v3 turbo on the Neural Engine, loaded from Documents/whisper.
/// No downloads at runtime; if the files are missing, Hindi input is simply unavailable.
extension AppModel {
    static let whisperModelFolder = "openai_whisper-large-v3-v20240930_626MB"

    func loadWhisper() async {
        let base = AppModel.docs.appendingPathComponent("whisper")
        let tok = base.appendingPathComponent("tokenizer")
        let prev = status
        // Best model first; fall back to the smaller one if the phone can't build it next to Gemma.
        for folder in [AppModel.whisperModelFolder, "openai_whisper-small"] {
            let model = base.appendingPathComponent(folder)
            guard FileManager.default.fileExists(atPath: model.path) else { continue }
            status = prev + " · loading Hindi speech (\(folder.contains("small") ? "small" : "turbo"))…"
            let t0 = Date()
            do {
                let w = try await WhisperTranscriber(modelFolder: model, tokenizerFolder: tok, prewarm: true)
                whisper = w
                let secs = Date().timeIntervalSince(t0)
                status = prev + String(format: " · Hindi ready (%.0fs)", secs)
                log(["event": "whisper_loaded", "model": folder, "secs": secs])
                return
            } catch {
                log(["event": "whisper_failed", "model": folder, "error": "\(error)".prefix(300).description])
            }
        }
        status = prev + " · Hindi speech unavailable"
    }

    func whisperTranscribe(_ samples: [Float]) async -> String? {
        guard let w = whisper as? WhisperTranscriber, !samples.isEmpty else { return nil }
        let t0 = Date()
        do {
            let r = try await w.transcribe(samples: samples, sampleRate: 16000, language: nil)
            log(["event": "whisper_heard", "ms": Int(Date().timeIntervalSince(t0) * 1000), "lang": r.language,
                 "seconds_audio": Double(samples.count) / 16000])
            return r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            log(["event": "whisper_error", "error": "\(error)"]); return nil
        }
    }

    /// Self-test helper: transcribe a WAV in Documents.
    func whisperTranscribeFile(_ relativePath: String) async -> String? {
        let url = AppModel.docs.appendingPathComponent(relativePath)
        guard let file = try? AVAudioFile(forReading: url),
              let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: file.fileFormat.sampleRate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        do { try file.read(into: buf) } catch { return nil }
        guard let ch = buf.floatChannelData else { return nil }
        let samples = Array(UnsafeBufferPointer(start: ch[0], count: Int(buf.frameLength)))
        guard let w = whisper as? WhisperTranscriber else { return nil }
        let t0 = Date()
        let r = try? await w.transcribe(samples: samples, sampleRate: file.fileFormat.sampleRate, language: nil)
        log(["event": "whisper_file", "file": relativePath, "ms": Int(Date().timeIntervalSince(t0) * 1000),
             "lang": r?.language ?? "-", "text": r?.text ?? "-"])
        return r?.text
    }
}
