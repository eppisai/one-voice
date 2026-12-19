import Foundation
import AVFoundation
import Speech

/// Apple's on-device Hindi dictation (iOS 26 SpeechAnalyzer + DictationTranscriber).
/// Needs a one-time model download while online; after that it runs with no network.
@available(iOS 26.0, *)
final class HindiDictation {
    static let locale = Locale(identifier: "hi-IN")
    private(set) var ready = false
    var lastDebug = ""

    /// Reserve and download the Hindi model if needed. Returns a short status for the log.
    func prepare() async -> String {
        let supported = await DictationTranscriber.supportedLocales
        guard supported.contains(where: { $0.identifier.replacingOccurrences(of: "_", with: "-").hasPrefix("hi") }) else { return "unsupported" }
        let t = DictationTranscriber(locale: Self.locale, preset: .shortDictation)
        do {
            _ = try? await AssetInventory.reserve(locale: Self.locale)
            if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
                try await req.downloadAndInstall()
            }
            ready = true
            return "ready"
        } catch {
            return "failed: \(error)"
        }
    }

    /// Transcribes recorded audio in one batch, on the device.
    func transcribe(_ buffers: [AVAudioPCMBuffer]) async throws -> String {
        try Task.checkCancellation()
        guard buffers.contains(where: { $0.frameLength > 0 }) else { return "" }
        let t = DictationTranscriber(locale: Self.locale, preset: .shortDictation)
        guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else {
            throw NSError(domain: "dictation", code: 1, userInfo: [NSLocalizedDescriptionKey: "no audio format"])
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [t])
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        // Collect every result; keep the latest text per audio range (finals replace volatile ones).
        let collector = Task { () throws -> (String, Int) in
            var finals = ""
            var lastVolatile = ""
            var n = 0
            for try await r in t.results {
                try Task.checkCancellation()
                n += 1
                let s = String(r.text.characters)
                if r.isFinal { finals += s; lastVolatile = "" } else { lastVolatile = s }
            }
            return (finals + lastVolatile, n)
        }
        // The results task is unstructured. Stop it explicitly even when the
        // analyzer is still suspended in start or finalization.
        let abort: @Sendable () -> Void = {
            cont.finish()
            collector.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                try await analyzer.start(inputSequence: stream)
                var frames = 0
                for b in buffers {
                    try Task.checkCancellation()
                    if let c = Self.convert(b, to: fmt), c.frameLength > 0 {
                        frames += Int(c.frameLength)
                        cont.yield(AnalyzerInput(buffer: c))
                    }
                }
                cont.finish()
                guard frames > 0 else {
                    throw NSError(domain: "dictation", code: 2, userInfo: [NSLocalizedDescriptionKey: "no audio frames"])
                }
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                let (text, n) = try await collector.value
                try Task.checkCancellation()
                lastDebug = "fmt \(fmt.sampleRate)Hz/\(fmt.commonFormat.rawValue) frames \(frames) results \(n)"
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                if !Task.isCancelled { abort() }
                throw error
            }
        } onCancel: { abort() }
    }

    static func convert(_ buf: AVAudioPCMBuffer, to fmt: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard buf.frameLength > 0, buf.format.sampleRate > 0, fmt.sampleRate > 0 else { return nil }
        if buf.format == fmt { return buf }
        guard let conv = AVAudioConverter(from: buf.format, to: fmt) else { return nil }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * fmt.sampleRate / buf.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true; status.pointee = .haveData; return buf
        }
        return err == nil ? out : nil
    }

    /// Reads a WAV from Documents into one buffer (self-test only).
    static func readFile(_ url: URL) -> AVAudioPCMBuffer? {
        guard let f = try? AVAudioFile(forReading: url),
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)) else { return nil }
        try? f.read(into: b)
        return b
    }
}
