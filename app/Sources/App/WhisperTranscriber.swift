//  WhisperTranscriber.swift
//  One Voice: offline Hindi / English / Hinglish speech-to-text with WhisperKit (Core ML Whisper).
//
//  Needs only the WhisperKit Swift package (https://github.com/argmaxinc/WhisperKit, exact 1.2.0,
//  product "WhisperKit"). Nothing here touches the network: models and tokenizer are read from
//  local folders and WhisperKit's own downloader is switched off. See docs/whisper-setup.md.
//
//  Usage:
//      let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
//      let stt = try await WhisperTranscriber(
//          modelFolder: docs.appendingPathComponent("whisper/openai_whisper-large-v3-v20240930_626MB"),
//          tokenizerFolder: docs.appendingPathComponent("whisper/tokenizer"))
//      let (text, lang) = try await stt.transcribe(samples: pcm, sampleRate: 16_000)          // auto-detect
//      let (hiText, _) = try await stt.transcribe(samples: pcm, sampleRate: 48_000, language: "hi") // forced

import AVFoundation
import CoreML
import Foundation
import WhisperKit

public enum WhisperTranscriberError: LocalizedError {
    case modelFolderMissing(String)
    case tokenizerMissing(String)
    case resampleFailed

    public var errorDescription: String? {
        switch self {
        case .modelFolderMissing(let path): return "Whisper model folder not found or incomplete: \(path)"
        case .tokenizerMissing(let path): return "Whisper tokenizer.json not found (would need network): \(path)"
        case .resampleFailed: return "Could not resample audio to 16 kHz"
        }
    }
}

/// One loaded Whisper model. An actor, so calls are serialized (WhisperKit is not meant for
/// concurrent transcriptions on one instance). Call sites look the same as for a class:
/// `try await WhisperTranscriber(...)` and `try await stt.transcribe(...)`.
public actor WhisperTranscriber {
    /// Languages the app expects. If auto-detect returns anything else (Whisper often labels
    /// Hindi speech as Urdu "ur" and then writes Urdu script), the clip is decoded again with "hi".
    public static let allowedLanguages: Set<String> = ["hi", "en"]
    public static let fallbackLanguage = "hi"

    private let whisperKit: WhisperKit
    public nonisolated let modelName: String

    /// - Parameters:
    ///   - modelFolder: folder holding MelSpectrogram.mlmodelc, AudioEncoder.mlmodelc, TextDecoder.mlmodelc.
    ///   - tokenizerFolder: folder laid out as `models/openai/whisper-large-v3/tokenizer.json`
    ///     (and `.../whisper-small/...`), or a folder with tokenizer.json at its top level.
    ///   - prewarm: compile and specialize the Core ML models one at a time before loading.
    ///     Lowers peak memory on the very first load on a device; costs a little load time after.
    public init(modelFolder: URL, tokenizerFolder: URL, prewarm: Bool = false) async throws {
        let fm = FileManager.default
        for part in ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"] {
            guard fm.fileExists(atPath: modelFolder.appendingPathComponent(part).path) else {
                throw WhisperTranscriberError.modelFolderMissing(modelFolder.appendingPathComponent(part).path)
            }
        }
        // WhisperKit falls back to downloading the tokenizer from Hugging Face if it finds no local
        // tokenizer.json. Refuse to start instead, so audio-to-text can never need a server.
        let candidates = Self.tokenizerCandidates(modelFolder: modelFolder, tokenizerFolder: tokenizerFolder)
        guard candidates.contains(where: { fm.fileExists(atPath: $0.appendingPathComponent("tokenizer.json").path) }) else {
            throw WhisperTranscriberError.tokenizerMissing(candidates.map(\.path).joined(separator: " | "))
        }

        // Compute units: mel on CPU (tiny), encoder and decoder on the Neural Engine (with CPU as
        // fallback). Leaves the GPU free for llama.cpp / Gemma running in the same app.
        let compute = ModelComputeOptions(
            melCompute: .cpuOnly,
            audioEncoderCompute: .cpuAndNeuralEngine,
            textDecoderCompute: .cpuAndNeuralEngine
        )
        let config = WhisperKitConfig(
            modelFolder: modelFolder.path,
            tokenizerFolder: tokenizerFolder,
            computeOptions: compute,
            verbose: false,
            logLevel: .error,
            prewarm: prewarm,
            load: true,
            download: false // never fetch models from the network
        )
        whisperKit = try await WhisperKit(config)
        modelName = modelFolder.lastPathComponent
    }

    /// Transcribe one short voice command.
    /// - Parameters:
    ///   - samples: mono Float PCM in [-1, 1].
    ///   - sampleRate: rate of `samples` (resampled to 16 kHz if different).
    ///   - language: nil = auto-detect (limited to hi/en, see `allowedLanguages`); "hi" or "en" = forced.
    /// - Returns: trimmed text and the language code used ("hi", "en", ...).
    public func transcribe(samples: [Float], sampleRate: Double, language: String? = nil) async throws -> (text: String, language: String) {
        let audio = try Self.resampleTo16k(samples, from: sampleRate)
        guard audio.count >= 16_000 / 5 else { return ("", language ?? "en") } // under 0.2 s: nothing to do

        var (text, lang) = try await decode(audio, language: language)
        if language == nil, !Self.allowedLanguages.contains(lang) {
            (text, lang) = try await decode(audio, language: Self.fallbackLanguage)
        }
        return (text, lang)
    }

    /// Free the Core ML models (for example before loading a large LLM). Create a new instance to use again.
    public func unload() async {
        await whisperKit.unloadModels()
    }

    // MARK: - Private

    private func decode(_ audio: [Float], language: String?) async throws -> (String, String) {
        let options = Self.decodingOptions(language: language, longAudio: audio.count > 30 * 16_000)
        let results = try await whisperKit.transcribe(audioArray: audio, decodeOptions: options)
        let text = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let lang = language ?? results.first?.language ?? "en"
        return (text, lang)
    }

    /// Low-latency settings for short commands: greedy decoding at temperature 0 with no
    /// temperature fallback (one decoder pass), no timestamps, special tokens stripped.
    static func decodingOptions(language: String?, longAudio: Bool) -> DecodingOptions {
        DecodingOptions(
            verbose: false,
            task: .transcribe,                // never translate: Hindi stays Hindi
            language: language,
            temperature: 0,
            temperatureFallbackCount: 0,      // single greedy pass
            usePrefillPrompt: true,
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: true,
            wordTimestamps: false,
            suppressBlank: true,
            compressionRatioThreshold: 2.4,
            logProbThreshold: -1.0,
            noSpeechThreshold: 0.6,
            concurrentWorkerCount: 1,
            chunkingStrategy: longAudio ? .vad : ChunkingStrategy.none
        )
    }

    static func tokenizerCandidates(modelFolder: URL, tokenizerFolder: URL) -> [URL] {
        let name = modelFolder.lastPathComponent.lowercased()
        var repos: [String] = []
        if name.contains("large-v3") { repos.append("whisper-large-v3") }
        if name.contains("small") { repos.append("whisper-small") }
        if repos.isEmpty { repos = ["whisper-large-v3", "whisper-small", "whisper-base", "whisper-tiny"] }
        return repos.map { tokenizerFolder.appendingPathComponent("models/openai/\($0)") } + [tokenizerFolder, modelFolder]
    }

    static func resampleTo16k(_ samples: [Float], from sampleRate: Double) throws -> [Float] {
        if abs(sampleRate - 16_000) < 1 || samples.isEmpty { return samples }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { throw WhisperTranscriberError.resampleFailed }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        guard let out = AudioProcessor.resampleAudio(fromBuffer: buffer, toSampleRate: 16_000, channelCount: 1) else {
            throw WhisperTranscriberError.resampleFailed
        }
        return AudioProcessor.convertBufferToArray(buffer: out)
    }
}
