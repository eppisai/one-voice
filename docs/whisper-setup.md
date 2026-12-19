# Offline Whisper (WhisperKit) setup: Hindi, English and Hinglish

Speech-to-text runs fully on the phone with WhisperKit 1.2.0 (Core ML Whisper). Apple's
on-device recognizer has no offline Hindi, so Whisper is the Hindi path. Nothing in this path
talks to a server: models and tokenizer are local files, and WhisperKit's downloader is off.

## Models (on the Mac in `one-voice/models/whisper/`, git-ignored)

| Folder | Size on disk | Role |
|---|---|---|
| `openai_whisper-large-v3-v20240930_626MB/` | 626 MB | Main model. large-v3 **turbo** (OpenAI's v20240930 release, 4-layer decoder), compressed. Listed as supported for A16 / iPhone 15 in argmaxinc's `config.json`. |
| `openai_whisper-small/` | 483 MB | Fallback. Multilingual small, uncompressed. Faster, noticeably worse at Hindi. (A 216 MB compressed variant `openai_whisper-small_216MB` exists in the same HF repo if memory is tight; it was not downloaded or tested.) |
| `tokenizer/models/openai/whisper-large-v3/` | 2.7 MB | `tokenizer.json`, `tokenizer_config.json`, `config.json` from HF `openai/whisper-large-v3`. Used by the turbo model. |
| `tokenizer/models/openai/whisper-small/` | 2.7 MB | Same three files from `openai/whisper-small`. Used by the small model. |

Each model folder holds `MelSpectrogram.mlmodelc`, `AudioEncoder.mlmodelc`, `TextDecoder.mlmodelc`,
`config.json` and `generation_config.json`. Source: HF repo `argmaxinc/whisperkit-coreml`
(model folders) and `openai/whisper-*` (tokenizers). All file sizes were checked against the HF listing.

The tokenizer layout `tokenizer/models/openai/<name>/` is what WhisperKit 1.2.0 looks for first
when you pass `tokenizerFolder: .../tokenizer`. If WhisperKit found no local `tokenizer.json`,
it would try to download one from Hugging Face. `WhisperTranscriber` checks for the file first and
throws `tokenizerMissing` instead, so that network fallback can never happen.

## Where the app looks on the phone

Copy everything into the app's `Documents/whisper/` (keep the folder names):

```
Documents/whisper/openai_whisper-large-v3-v20240930_626MB/
Documents/whisper/openai_whisper-small/              (optional fallback)
Documents/whisper/tokenizer/models/openai/whisper-large-v3/
Documents/whisper/tokenizer/models/openai/whisper-small/
```

```sh
cd one-voice/models/whisper
xcrun devicectl device copy to --device <UDID> \
  --domain-type appDataContainer --domain-identifier <app bundle id> \
  --source openai_whisper-large-v3-v20240930_626MB \
  --destination Documents/whisper/openai_whisper-large-v3-v20240930_626MB
xcrun devicectl device copy to --device <UDID> \
  --domain-type appDataContainer --domain-identifier <app bundle id> \
  --source tokenizer --destination Documents/whisper/tokenizer
# optional: same again for openai_whisper-small
```

In the app:

```swift
let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
let stt = try await WhisperTranscriber(
    modelFolder: docs.appendingPathComponent("whisper/openai_whisper-large-v3-v20240930_626MB"),
    tokenizerFolder: docs.appendingPathComponent("whisper/tokenizer"))
let (text, lang) = try await stt.transcribe(samples: pcm, sampleRate: 48_000)   // auto: "hi" or "en"
let (hi, _)      = try await stt.transcribe(samples: pcm, sampleRate: 48_000, language: "hi")
```

`samples` is mono Float PCM; any sample rate is resampled to 16 kHz inside.
Source: `app/Sources/WhisperTranscriber.swift` (an `actor`, so calls are serialized).

## XcodeGen `project.yml`

```yaml
packages:
  WhisperKit:
    url: https://github.com/argmaxinc/WhisperKit
    exactVersion: 1.2.0

targets:
  OneVoice:            # your app target
    dependencies:
      - package: WhisperKit
        product: WhisperKit
```

The current `app/project.yml` compiles only `Sources/App`, so `app/Sources/WhisperTranscriber.swift`
is not built yet. Either move it into `app/Sources/App/` or add `- path: Sources/WhisperTranscriber.swift`
under the target's `sources`, together with the package lines above, then re-run `xcodegen`.

WhisperKit 1.2.0 needs iOS 16+ and pulls in only `swift-argument-parser` (its tokenizer and hub
code are now inside its own `ArgmaxCore` target; swift-transformers is no longer a dependency).
Link only the `WhisperKit` product, not `ArgmaxOSS` (that adds TTSKit and SpeakerKit).

## Info.plist and build settings

- `NSMicrophoneUsageDescription`: needed for recording. `NSSpeechRecognitionUsageDescription` is
  **not** needed for Whisper (only for Apple's SFSpeechRecognizer).
- No network entitlement or ATS change is needed: Whisper makes no requests.
- Recommended: the `com.apple.developer.kernel.increased-memory-limit` entitlement, because Gemma
  (3.1 GB) and Whisper turbo share one process on a 6 GB phone.
- Optional: mark `Documents/whisper` as excluded from iCloud backup (`URLResourceValues.isExcludedFromBackup = true`)
  so 600+ MB of models are not backed up.
- Do not add the `.mlmodelc` folders to the Xcode target as resources; they are copied to Documents.

## Settings used in `WhisperTranscriber`

- Compute units: mel spectrogram on CPU; **audio encoder and text decoder on the Neural Engine**
  (`.cpuAndNeuralEngine`), which leaves the GPU to llama.cpp / Gemma.
- Decoding for short commands: greedy, temperature 0, **no temperature fallback** (one decoder
  pass), no timestamps, no word timestamps, special tokens stripped, task `transcribe` (never
  translate), one worker. VAD chunking only for audio longer than 30 s.
- Language: auto-detect by default. If Whisper detects anything other than `hi` or `en` (it often
  labels Hindi as Urdu and writes Urdu script), the clip is decoded again with `hi`.
- `prewarm: true` in the initializer compiles the models one at a time before loading. Use it
  for the very first launch if memory is tight.
- `unload()` frees the Core ML models (for example before loading Gemma).

## Results on the Mac (M4 Pro, macOS 26, run with the network blocked by `sandbox-exec`)

Test clips came from macOS `say` (Rishi for English, Lekha for Hindi), converted to 16 kHz mono WAV.
Times are per clip, steady state (second run), including language detection.

| Clip (spoken) | turbo (626 MB) | small (483 MB) |
|---|---|---|
| EN "Please set an alarm for seven thirty tomorrow morning and remind me to call my mother." (5.3 s) | en, 0.75 s: "Please set an alarm for 7.30 tomorrow morning and remind me to call my mother." | en, 0.23 s: same text |
| HI "मेरा नाम अमन है और मुझे चाय पसंद है" (2.7 s) | hi, 0.91 s: "मेरा नाम अमन है और मुझे चाय पसंद है." (exact) | hi, 0.40 s: "मेरा नाम आमन है, और मुझे चाई पसन्द है." |
| Hinglish typed in Latin, "Aaj Bengaluru mein mausam kaisa hai?" (2.1 s) | hi, 0.83 s: "आज बेंगलरुमीन मोसम केस है." | hi, 0.31 s: "आज भेंगलरु मीन मोसम के सहें" |
| Same Hinglish typed in Devanagari for Lekha (2.1 s) | hi, 0.86 s: "आज बेंगलोरू में मौसम कैसा है?" | hi, 0.32 s: "आज भेंगलुरू में मोसम कैसा है?" |
| Code-mixed "कल सुबह सात बजे का alarm set कर दो" (2.4 s) | hi, 0.91 s: "कल सुबह साथ बजे का अलार्म सेट कर दो." | hi, 0.42 s: "अगर सुबह साथ बजे का अलार्म सेख कर दो" |
| Same clip, forced `en` | 0.78 s: "KAL SUBHAY 7 BAJE KA ALARM SET KER DOW." (romanized) | not run |

The Latin-script Hinglish clip is a weak test: Lekha mispronounces romanized text. Real Hinglish
speech is detected as `hi` and comes out in **Devanagari**, with English words transliterated
(alarm -> अलार्म). Forcing `en` on Hinglish gives romanized text from turbo; small instead
translates it ("Today is Bangalore Meen Moussam case.").

Model load times (Mac):

| | turbo | small |
|---|---|---|
| First load (Core ML / Neural Engine compile) | 58 s | 20 s |
| Later loads (compiled cache) | 1.0 s | 0.5 s |

Not measured on the iPhone. Expect the first load on the A16 to be slower than the Mac's
(minutes for turbo is normal) and per-clip latency to be roughly 2-3x the Mac numbers. The
compiled cache can be dropped by iOS (storage pressure, OS update), which brings back one slow load.
Mac process footprint while running turbo: 125 MB peak footprint, 493 MB max RSS (Neural Engine
memory is not fully counted there); phone memory is not measured.

## Spoken PIN: how digits are written

| Spoken | turbo | small |
|---|---|---|
| "my PIN is four eight two one" | `My pin is 4821` | `My pin is 4821.` |
| "My PIN is, four, eight, two, one." (pauses) | `My pin is 4821` | `My pin is 4, 8, 2, 1.` |
| "मेरा पिन चार आठ दो एक है" | `मेरा पिन चार आथ 2-1 है.` | `मेरा पिन्चारात डो एक है` |
| "मेरा पिन है, चार, आठ, दो, एक" (pauses) | `मेरा पिन है 4, 8, 2, 1.` | `मेरा पिन है चार आत डो एक` |

So a PIN detector must accept all of these in one string:
- ASCII digits, run together (`4821`) or split by `, ` or `-` (`4, 8, 2, 1`, `2-1`);
- Hindi number words, including misspellings Whisper produces: चार, आठ/आथ/आत, दो/डो, एक, and by
  extension शून्य/ज़ीरो, तीन, पांच/पाँच, छह/छः/छे, सात/साथ, नौ/नो;
- mixed forms in one utterance (`चार आथ 2-1`);
- words glued together (`पिन्चारात` = पिन चार आठ), so match on substrings, not only whole words;
- Devanagari digits ० to ९ (not seen in these tests, but Whisper can emit them);
- "pin" may also come out as पिन or पिन्.
English number words ("four") did not appear: English speech always came out as digits.
