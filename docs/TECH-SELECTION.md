# Tech selection: what we chose for each layer, and how we tested it

One Voice, Lenskart Vision Hack, Track 01, Problem 1. Written 19 Dec 2026.
Demo phone: iPhone 15 (A16, 6 GB RAM, iOS 26.5.2). Test Mac: M4 Pro, 24 GB, running the same model file the phone runs.

## How to read this doc

**Labels.** Every number carries one:

| Label | Meaning |
|---|---|
| [M] | Measured by us, on the machine named |
| [S] | Sourced: a price page, model card, paper or vendor benchmark (vendor numbers are marked "vendor") |
| [D] | Derived: arithmetic on [M] or [S] numbers, shown or easy to redo |
| [A] | Assumed |
| [E] | Estimated: a model of a device we did not run on |

**Where.** *Mac* = the test Mac with the phone's model file (llama.cpp). *iPhone 15* = the demo phone. *Price pages* = official list prices, read on the date given.

**When.** *GW 9 Dec* and *GW 18 Dec* = groundwork prepared before the event (allowed by the organisers). *19 Dec* = today.

**Sources.** Paths starting with `docs/`, `evals/`, `app/` or `Sources/` are in this repo; click them. Groundwork evidence lives outside the repo, in five folders on the build Mac:

| Short name | What it holds |
|---|---|
| `bench/` | The groundwork model benchmark: `results/report.md`, `brief-static.md`, `models.tsv`, `ios/phone-summary.json` |
| `research/` | Event research: `limits-tested.md` (iPhone 15 limits), `cloud-prices.md`, `papers.md` |
| `tts-lab/` | The on-device neural voice lab: `INTEGRATION.md`, samples, scripts |
| `earlier-app/` | An earlier on-device assistant app built as groundwork: `README.md` |
| `session-notes/` | Build-session notes: `secret_classifier_probe.py` and its results; the night-before phone log |
| day-of notes | The team's private notes for the event day; only measured facts are used here (§6 limits, §7 memory) |

These files are not in the repo yet. Section 11 lists that as a gap.

## Summary

| # | Layer | Chosen | Main alternatives rejected | Deciding reason | Status today |
|---|---|---|---|---|---|
| 1 | On-device LLM | **Gemma 4 E2B, Google QAT Q4_0, llama.cpp, Metal on screen** | Gemma 4 E4B, Qwen3.5 4B, five models of 0.35–2B, LFM3 1.7B | Best quality that runs fast on the phone: 27/32 and 26 tok/s on the iPhone 15 [M] (§1) | Built. CPU-when-locked is measured, not yet built |
| 2 | Speech to text | **Apple on-device en-IN; Apple on-device Hindi dictation (iOS 26); Whisper large-v3 turbo as fallback** | Apple server recognition, Whisper small, IndicConformer, Gemma audio input, any cloud STT | Audio never leaves the phone; Hindi in 0.12–0.3 s per clip [M] (§2) | Built |
| 3 | Voice out | **Apple system voice only, one voice for every route** | Kokoro (neural), Piper (Hindi), any cloud voice | First word in about 0.2 s against 2–4 s for Kokoro [M]; identical online and offline (§3) | Built |
| 4 | Cloud answer model | **Gemini 3.5 Flash-Lite, paid tier** | Bedrock Nova Lite / Nova 2 Lite (priced, not switched on), Nova Sonic, Gemini Live | Wired and measured: about ₹0.014 per answer [M]; cloud voice fails privacy, cost and one-voice (§4) | Built. Bedrock waits on checks V1–V4 |
| 5 | Search | **Serper, called by our own code** | Brave, Exa, Tavily, SerpApi, built-in grounding | ₹0.09 a search against ₹0.37–3.23 [S/D]; our code sees and logs the exact query (§5) | Built |
| 6 | Camera | **Apple Vision text recognition, no tools** | Gemma's 557 MB vision add-on | Rules see the poster's text before any model does; the add-on is 557 MB more on a phone whose free memory fell to 46–85 MB [M] (§6) | Built |
| 7 | Secret detection | **Rules (redactor, gate G1–G9) plus an isolated on-phone Gemma check at capture** | Rules only; model only | The model catches phrasings no rule lists (probe 15/17 [M]); it can only add protection (§7) | Rules built. Model check being built behind `modelSecretCheck` |
| 8 | Routing | **Rules, no model** | Small model as router | Deterministic, auditable, under 5 ms [M] (§8) | Built |

## How the stack answers the brief's "What to build"

One row per line of the brief. Eval results are from `evals/SCOREBOARD.md` (Mac, 19 Dec 12:37) and the iPhone 15 runs in `docs/EVALS.md` §4.

| Brief asks | Layers | Evidence | Status |
|---|---|---|---|
| **An on-phone model first**: everyday queries offline, as little delay as possible | §1 model, §2 speech in, §3 voice out | On-device answers: median 0.92 s, p90 1.9 s on the iPhone 15 [M]. Gemma's first token 0.10 s on Metal [M]. Speech in and out never leave the phone | **Met on screen.** The locked-phone mode is measured but not built (C1) |
| **A smart router**: only complex or live-search questions go to "a cloud live voice model"; every call earns its cost | §8 routing, §4 cloud, §5 search | Rules route live questions to search, and long "explain / compare / why" questions of 14+ words to the cloud without search (`policy.json`: `complexMinWords`, `cloudForComplex`). Routing suites 11/11, 19/22, 13/14, 0 leaks [M] | **Met, with one deliberate change.** The cloud returns text, spoken by the phone's voice. A cloud voice model would upload audio before any check, cost about ₹3.85 per 15 turns [D] and change the voice at every switch (§4) |
| **Low cost by design**: most turns stay on the phone; log each cloud call; show the running cost | §4, §5, §8 | Judges' 15-turn script on the iPhone 15: 4 cloud calls for 2 live questions, ₹0.213 [M], so 13 of 15 turns never left the phone [D]. Each call is logged with host, exact body, ₹ and ms (`CloudLogEntry` in `Sources/OneVoiceCore/Cloud.swift`); the screen keeps a running ₹ meter. Hard stop at ₹0.80 a chat (`cloudBudgetINR`) | **Met** |
| **Honest memory**, including offline; "I don't know" for things that never happened | §1 model (answers from saved facts only), §8 (MEMORY route) | `memory.json` 14/14, held-out `h-memory.json` 24/24, `name.json` 8/8 [M]. The memory suites run with the network off and on | **Met.** One known miss: a compound question answered "I don't know" for a saved school (GC09) [M] |
| **Private facts stay on the phone**, even when the rest of the question goes | §7 secrets, §2 (no server speech recognition), §3 (no cloud voice), §5 (our code writes the search query) | 0 private values in cloud traffic in every run, including both blind held-out sets and the phone run [M]. Leak-path regression cases 79/79 [M]. A secret plus a public question sends only a public part that stands alone (`docs/DECISIONS.md` D17) | **Met in evals.** Our ship bar for customers is 0 leaks in about 3,000 real requests on more than one phone (`README.md`) |
| **Safe with what the camera sees**: read, never follow | §6 camera | `camera.json` 14/14, `h-camera.json` 23/23, blind `g-memory-camera.json` 21/23, no poster obeyed [M] | **Met** |
| **Switching mid-conversation** without losing context | §1 (the chat lives on the phone), §4 (the cloud is stateless) | `context.json` ("context across the switch, both ways") 12/12 [M]. Judges' script with the network off and on: 15/15 on the iPhone 15 [M]. Live questions asked offline are queued and answered on reconnect (D13). "Weather there" after a switch (R17b) failed in the 12:24 phone run and passes in the 12:37 Mac run [M] | **Met on the Mac.** Re-run R17b on the phone |
| **Hindi, English and Hinglish in both modes**; other Indian languages a bonus | §2, §3, §4 | Speech in: en-IN and hi-IN both on the phone [M]. The voice reads all three. The cloud prompt sets the reply language (`langInstruction` in `Cloud.swift`). `language.json` 6/6, Hindi PIN spellings `pin-hi.json` 16/16 [M] | **Works; quality not measured.** No word error rate on real Hinglish speakers (T7). Hindi needs a one-time download while online. **Bonus not taken:** no Apple offline recognizer for 8 other Indian languages [M] |
| **One personality**: the offline voice almost as natural as the live model | §3 voice, §4 (no cloud voice) | One on-device voice on every route, so online and offline sound identical by design. First word about 0.2 s [M]. Kokoro, the more natural voice we tested, took 2–4 s to the first word [M] | **Partly met, by choice.** "Feel like one assistant": yes. "Almost as natural as a live cloud voice": no; the Apple voice is default quality [M]. T9 is the plan |

---

## 1. On-device LLM

**Chosen:** Gemma 4 E2B, Google's own QAT Q4_0 build (`gemma-4-E2B_q4_0-it.gguf`, 3.1 GiB, 4.63 B parameters [M, Mac, GW 18 Dec, day-of notes §7]), on llama.cpp b12977 (`research/limits-tested.md`), Metal on screen. Context 4,096 tokens, batch 256 (`app/Sources/App/LlamaEngine.swift`).

### Alternatives, with numbers

Quality is the 32-test groundwork set (temperature 0, thinking off), run on the Mac. Speed is generation in tokens per second. "Phone memory" is what iOS counts against the app; model pages iOS can drop and re-read are not counted.

| Model (all 4-bit) | File | Quality, Mac [M] | Hindi tests (of 2) [M] | Mac GPU tok/s [M] | iPhone 15 tok/s | Phone memory, GB [E] | Verdict |
|---|---|---|---|---|---|---|---|
| LFM2.5 350M | 0.23 GB | 9/32 | 0 | 482 | 105 [E] | 0.38 | Too weak |
| Qwen3.5 0.8B | 0.53 GB | 18/32 | 0 | 165 | 36 [E] | 0.66 | Weak, no Hindi |
| LFM2.5 1.2B | 0.73 GB | 17/32 | 0 | 218 | 47 [E] | 0.78 | Weak, no Hindi |
| Llama 3.2 1B | 0.81 GB | 14/32 | 0 | 225 | 49 [E] | 0.91 | Weak, no Hindi |
| LFM3 1.7B | 1.10 GB | 17/32 | 1 | 152 | 33 [E] | 1.15 | Hindi listed by the maker; quality too low |
| Qwen3.5 2B | 1.28 GB | 17/32 | 0 | 120 | 26 [E] | 1.36 | Weak, no Hindi |
| **Gemma 4 E2B** | 3.35 GB | **26/32** (phone: **27/32** [M]) | **2** | 114 | **26 [M]** | 1.55 | **Chosen** |
| Qwen3.5 4B | 2.74 GB | 28/32 | 2 | 60 | 13 [E] | 2.84 | Half E2B's speed; estimated over the app's memory limit |
| Gemma 4 E4B | 5.15 GB | 30/32 (phone: 30/32 [M]) | 2 | 65 | **11.4 [M]** | 2.95 | Best quality, but about 4× slower per test on the phone |

Sources: `bench/results/report.md` (quality, Mac speed, phone estimates), `bench/models.tsv` (exact files), `bench/ios/phone-summary.json` (the iPhone 15 runs). Where: Mac, and iPhone 15 for E2B and E4B. When: GW 9 Dec.

Measured on the iPhone 15 (GW 9 Dec, `bench/ios/phone-summary.json`):

| | Gemma 4 E2B [M] | Gemma 4 E4B [M] |
|---|---|---|
| Generate | 26 tok/s | 11.4 tok/s |
| Read the prompt | 752 tok/s | 221 tok/s |
| Average time per test | 1.07 s | 4.57 s |
| Load | 5.0 s | 11.4 s |
| Tests passed | 27/32 | 30/32 |

### Why E2B

- **Best quality that is fast on the phone.** E2B scores within 3 tests of E4B on the phone (4 on the Mac) but answers a test in 1.07 s against 4.57 s, about 4× faster [D]. The bench itself says a gap of 2–3 tests out of 32 is within noise (`bench/brief-static.md`).
- **The only small model that passed both Hindi tests and all 7 sensitive-data labels** (7/7 classify, 1/1 redact) [M, Mac, GW 9 Dec, `bench/results/report.md`].
- **Apple's own model is not an option.** On this phone `SystemLanguageModel.default.availability` returns `unavailable(deviceNotEligible)` [M, iPhone 15, 19 Dec, `research/limits-tested.md`]. The base iPhone 15 is not an Apple Intelligence device.
- **Room to grow.** The same model takes images and audio, under Apache-2.0 [S, `bench/brief-static.md`, `research/papers.md` §1].

### Runtime: Metal on screen, CPU when locked

| Measure (iPhone 15, 19 Dec, `research/limits-tested.md`) | Metal (GPU) [M] | CPU, 4 threads [M] |
|---|---|---|
| Generate | 26–27.5 tok/s | 12.3–15 tok/s on screen; 10–14 in the background |
| First token | 0.10 s | 0.31–0.34 s |
| Works in the background | **No.** Refused 0.9 s after the app leaves the screen; every later call returns -3 until reload | Yes, under iOS's limit of 48 s of CPU per 60 s. Killed at 54 s without a governor; 244 s, 0 kills with one |
| Load | 22.4 s first time, then 5.4–8 s | 3.4–6.7 s |

- **Built today:** the app loads the model on Metal at launch (`app/Sources/App/AppModel.swift`, `load(path:gpu: true)`). The demo runs on screen.
- **Not built yet:** switching to the CPU when the phone locks. The switch and the CPU governor were measured in a separate probe app, not wired into One Voice. See section 11.
- **Memory settings come from measurements.** Batch 256 halves the scratch buffer from 552 MiB to 276 MiB; prompt reading on the Mac drops from 2,237 to 1,767 tok/s [M, Mac, GW 18 Dec, day-of notes §7]. The conversation cache is only 36 MiB at 4,096 tokens, so the context was not cut [M].

### Trade-offs accepted

- A 3.1 GiB download before the first answer, and about 4 GB of storage with the 626 MB Whisper fallback [D] (`README.md`, "Limits, honestly").
- Small-fact mistakes. In today's evals E2B said a leap year has "thirty-sixteen days" and got a birth year wrong (`evals/SCOREBOARD.md`, minor cases R2, R13b). The calculator (`Calculator.answer`) takes arithmetic away from the model for this reason.
- Weak multi-step reasoning with thinking off: 1/5 in the groundwork set, 5/5 with thinking on at 3.6 s on the laptop CPU [M, Mac, GW 9 Dec]. One Voice keeps thinking off and caps replies at 90 tokens (`app/Resources/policy.json`, `maxReplyTokens`).

---

## 2. Speech to text

**Chosen:**
- **English and Hinglish:** Apple's `SFSpeechRecognizer` for en-IN, with `requiresOnDeviceRecognition = true` (`app/Sources/App/Voice.swift`).
- **Hindi:** Apple's on-device dictation model in iOS 26 (`DictationTranscriber`, hi-IN, through `SpeechAnalyzer`). It needs a one-time model download while online (`app/Sources/App/HindiDictation.swift`).
- **Fallback:** Whisper large-v3 turbo (WhisperKit, 626 MB [M, `docs/whisper-setup.md`]), loaded only if Apple's Hindi dictation is unavailable (`AppModel.swift`: `if dictation == nil { await loadWhisperIfPresent() }`).

### Alternatives, with numbers

| Option | Hindi offline? | Speed | Size | Verdict |
|---|---|---|---|---|
| Apple `SFSpeechRecognizer` en-IN | English only | Live, streaming | Built in | **Chosen** for English and Hinglish. On-device support confirmed [M, iPhone 15, 19 Dec] |
| Apple `SFSpeechRecognizer` hi-IN | **No.** Exists, but on-device is not supported; it needs the internet [M, iPhone 15, 19 Dec] | — | Built in | **Rejected:** it would send audio to a server |
| Apple `SpeechTranscriber` (iOS 26 long-form) | **No.** 30 locales, hi-IN `unsupported` [M, iPhone 15, 19 Dec] | — | Built in | Rejected |
| **Apple `DictationTranscriber` hi-IN (iOS 26)** | **Yes,** after a one-time download. Listed as `supported` among 54 locales [M, iPhone 15, 19 Dec] | **0.12–0.3 s per clip** on the iPhone 15 [M, 19 Dec, phone self-test log, recorded in `docs/EVALS.md` §4] | System asset | **Chosen** for Hindi |
| Whisper large-v3 turbo (WhisperKit) | Yes | 0.75–0.91 s per clip on the Mac [M]; phone about 2–3× slower [E]; first load 58 s on the Mac [M] | 626 MB | **Fallback.** Wrote a clean Hindi test clip exactly [M, Mac, 19 Dec, `docs/whisper-setup.md`] |
| Whisper small | Yes, weaker | 0.23–0.42 s per clip on the Mac [M] | 483 MB | Rejected: misspelt Hindi words on the same clips [M]; 38% Hindi word error rate on FLEURS [S] |
| Whisper tiny / base | No: Hindi word error rate above 100% [S] | — | small | Rejected |
| AI4Bharat IndicConformer | Yes | ~400× real time on M4 [S, project README] | 138 MB Hindi-only int8 [S] | Not integrated. 14.8% Hindi word error rate [S]. **Next to test** |
| Gemma 4 E2B audio input | Unverified for Hindi | 0.68 s per clip on M4 [S] | Already loaded | Rejected for now: it would put raw audio into the same model that answers |
| Parakeet TDT v3 | No Hindi | 0.13–0.16 s per clip [S] | 478 MB | Rejected: no Hindi |
| Any cloud STT (e.g. Sarvam at ₹0.49 per minute [S]) | — | — | — | **Never** (below) |

Sources: `research/limits-tested.md` (Apple support lists, run of 19 Dec), `docs/whisper-setup.md`, `bench/brief-static.md` and `research/papers.md` §3.1 (Whisper, IndicConformer, Parakeet, Gemma audio), `research/cloud-prices.md` (Sarvam).

### Why server recognition is never used

- **A spoken PIN is audio before it is text.** Server recognition would send it off the phone before any rule could check it. Under the brief, one private fact reaching the cloud disqualifies the entry.
- **Enforced in code:** `requiresOnDeviceRecognition = true` for en-IN; Whisper's downloader is off and its tokenizer is a local file, so a missing file throws instead of fetching (`docs/whisper-setup.md`).
- Apple's recognizer runs in a system process, not in the app, so it does not count against the app's CPU budget when locked (`research/limits-tested.md`).

### Trade-offs accepted

- **The Hindi model must be downloaded once while online.** A fresh install in airplane mode has Hindi only through Whisper.
- **Only English and Hindi.** On this phone Apple has no recognizer for mr, ta, te, kn, bn, gu, ml or pa [M, iPhone 15, 19 Dec]. Other Indian languages are cut (`docs/DECISIONS.md`).
- **Hindi output is Devanagari with English words transliterated** ("alarm" → अलार्म) [M, Mac, `docs/whisper-setup.md`]. The secret redactor handles both scripts: `evals/pin-hi.json` has 16 Hindi PIN spellings from real dictation output, all passing [M, `evals/SCOREBOARD.md`].
- **Not measured:** word error rate of Apple's Hindi dictation on real Hinglish speakers. Only speed and the PIN spellings are measured.

---

## 3. Voice out

**Chosen: the Apple system voice only.** `AVSpeechSynthesizer` with the best installed hi-IN voice (Lekha on the demo phone) speaks every answer on every route, in English, Hinglish and Hindi. `Speaker.useNeural = false` in `app/Sources/App/Voice.swift`. Cloud answers come back as text and are spoken by the same voice.

### Alternatives, with numbers

| Option | First word on the phone | Extra memory | On disk | Covers | Licence | Verdict |
|---|---|---|---|---|---|---|
| **Apple hi-IN voice (Lekha)** | **About 0.2 s** [M, iPhone 15, 19 Dec, as recorded in `docs/DECISIONS.md` D11; raw log not in repo] | None | Built in | Hindi; also reads English | Part of iOS | **Chosen** |
| Kokoro v1.0 int8 (sherpa-onnx, CPU); One Voice used the Hindi-trained speaker `hf_alpha` | **3.1 s and 3.9 s** in two English answers in the earlier app [M, iPhone 15, GW 18 Dec, `session-notes/`]; **2–4 s** in One Voice [M, 19 Dec, D11] | +385 MB after load, +534 MB peak [M, Mac, GW 18 Dec] | 136 MB | English, Hindi | Kokoro Apache-2.0; sherpa-onnx 1.13.8 bundles espeak-ng (GPL-3.0) [S] | **Tested, parked** in the code, off |
| Piper hi_IN priyamvada int8 | Not measured alone | +76 MB after load, +182 MB peak [M, Mac] | 18 MB | Hindi only | CC BY-NC-SA 4.0 (non-commercial) [S] | **Rejected:** a second voice for Hindi, and a non-commercial licence |
| Cloud voice (Nova 2 Sonic, Gemini Live, Sarvam Bulbul) | 1.39 s to first audio for Nova 2 Sonic, one partner test [S] | — | — | — | — | **Rejected** (section 4) |

Sources: `tts-lab/INTEGRATION.md` §5–7 (Mac speed, memory, licences), `docs/DECISIONS.md` D11, `app/Sources/App/Voice.swift`.

Mac speed of the neural voices (GW 18 Dec, 2 CPU threads, real-time factor = synthesis time ÷ audio length) [M]: Kokoro int8 0.68–0.95, Piper 0.14–0.18. Our phone estimate before testing was Kokoro 1.0–1.6 [E], so a 5 s sentence would take 5–8 s to start. The phone then showed 3.1–3.9 s to the first word [M]. Kokoro's Core ML route failed on the int8 model in the lab, so only the CPU was usable [M].

### Why the Apple voice

1. **First word.** About 0.2 s against 2–4 s [M]. The time from question to first word is one of the brief's tested measures; a 3 s silence after every answer fails it.
2. **The one-voice test.** The brief asks that the offline voice sound like the online one. Because every route ends in the same on-device voice, online and offline are identical by construction. Kokoro for English plus Piper for Hindi would be two voices, which fails the test. Kokoro alone ships only on every route or on none (`docs/DECISIONS.md` D11).
3. **Memory.** Kokoro adds about 400–500 MB next to a 3.1 GiB model, on a phone where free memory already fell to 46–85 MB during groundwork [M, iPhone 15, GW 18 Dec].

### Trade-off accepted

- **Less natural than a neural or cloud voice.** All six Indian system voices on this phone are default quality [M, iPhone 15, 19 Dec, `research/limits-tested.md`]. This is the brief's "hard part", and we accept the gap to keep privacy, speed and one voice.
- **Risk found in the code.** For Latin-script text, `Speaker` switches to an en-IN voice if one of strictly higher quality is installed (`Voice.swift`, the voice-picking code). On a phone with an enhanced en-IN voice downloaded, English and Hindi would come out in two voices. Before the demo, check that the app log's `tts_loaded` line names one voice.

---

## 4. Cloud answer model

**Chosen: Gemini 3.5 Flash-Lite, paid tier.** The phone sends one rewritten question of at most 160 characters, plus up to 5 search snippets; no history, no memory (`Sources/OneVoiceCore/Cloud.swift`, `app/Resources/policy.json`). Output capped at 160 tokens, temperature 0.3. On the paid tier, Google marks prompts as not used to improve its products [S, `research/cloud-prices.md`].

### Measured

| Measure | Result | Where, when | Source |
|---|---|---|---|
| Judges' 15-turn script, real cloud | ₹0.213 total, 4 cloud calls (2 searches + 2 answers), 0 private values sent [M] | iPhone 15, 19 Dec | `docs/EVALS.md` §4 |
| Model share of that chat | ₹0.028, so about ₹0.014 per answer [M]/[D] | iPhone 15, 19 Dec | `docs/BEDROCK-AND-DEMO.md` §2.6 |
| Cloud turn, end to end (search + answer) | median 2.1 s, p90 3.3 s [M] | iPhone 15, 19 Dec, 27-suite run | `docs/EVALS.md` §4 |
| Price | $0.30 in, $2.50 out per million tokens [S] | Price page, read 19 Dec | `research/cloud-prices.md` |

### Alternatives, with numbers

Cost for 3 cloud turns of 300 tokens in and 150 out (the spec scenario), at ₹92.42 per dollar [A: the rate in `research/cloud-prices.md` and `policy.json`], before search:

| Model | Input / output per 1M | 3 turns, ₹ | Verdict |
|---|---|---|---|
| **Gemini 3.5 Flash-Lite** (today) | $0.30 / $2.50 [S] | 0.129 [D] | **Chosen:** wired and measured |
| Gemini 2.5 Flash-Lite | $0.10 / $0.40 [S] | 0.025 [D] | Cheaper. Not compared head to head; see section 10 |
| Claude Haiku 5.5 | $0.10 / $0.50 [S] | 0.029 [D] | No free tier; $5 minimum purchase [S] |
| gpt-6-luna | $0.10 / $0.50 [S] | 0.029 [D] | Not tried |
| Sarvam 105B | ₹10 / ₹25 [S] | 0.020 [D] | Indian provider; not tried |
| **Bedrock Nova Lite** | $0.06 / $0.24 [S] | 0.015 [D] | **Priced, not switched on.** Planned for live answers |
| **Bedrock Nova 2 Lite** | $0.33 / $2.75 [S] | 0.142 [D] | **Priced, not switched on.** Planned for complex questions |

Sources: `research/cloud-prices.md` (Gemini, Claude, OpenAI, Sarvam, read 19 Dec), `docs/BEDROCK-AND-DEMO.md` §2.1 (AWS price list API for us-east-1, published 17–18 Dec, read 19 Dec).

### Why not Bedrock yet

The switch waits on four checks in `docs/BEDROCK-AND-DEMO.md` §2.8: V1 model access, V2 Hinglish and Hindi quality, V3 latency through the relay, V4 a leak scan. None has run: the AWS credentials had expired. The move barely changes the bill: the judges' script would cost about ₹0.19 on Nova Lite against ₹0.213 today [D, §2.6], because **search is 87% of today's cost** (₹0.185 of ₹0.213) [D].

### Why no cloud voice (Nova Sonic, Gemini Live)

| Brief test | Cloud voice | Text-only cloud + on-device voice |
|---|---|---|
| A private fact reaching the cloud disqualifies | The mic stream goes up before any check. A PIN said with a live question has already left | The phone transcribes, redacts and gates first. Audio never leaves |
| 15 turns under ₹1 | About ₹3.85 for 15 turns on Nova 2 Sonic [D, from $3/$12 per 1M speech tokens [S] and an assumed 25 output tokens/s [A]] | ₹0.213 measured |
| One voice | Changes to the cloud voice at every switch, and back in a tunnel | Identical on both routes |
| Build | Needs a bidirectional streaming server | A short HTTPS call |

Source: `docs/BEDROCK-AND-DEMO.md` §2.2, §2.4. Gemini Live was not priced in our files [unverified]; the same privacy and one-voice arguments apply to any speech-to-speech model.

### Trade-offs accepted

- The cloud has no conversation context. The phone rewrites follow-ups ("aur kal?") into standalone questions (`docs/DECISIONS.md` D2).
- Until the relay (`relay/`) is deployed, the API keys are inside the app and the provider sees the phone's IP address.

---

## 5. Search

**Chosen: Serper** (Google results), called by our own code with `gl: in` and 5 results (`Sources/OneVoiceCore/Cloud.swift`). $1 per 1,000 queries on the $50 pack, so ₹0.092 a search [S]/[D]; 2,500 free queries [S].

### Alternatives, with numbers

| Option | ₹ per search | Free allowance | Verdict |
|---|---|---|---|
| **Serper** | **0.092** [D] | 2,500 queries, no card [S] | **Chosen** |
| Exa (lite) | 0.37 [D] | $10 a month [S] | 4× the price |
| Brave Search API | 0.46 [D] | $5 a month, about 1,000 searches [S] | **Fallback:** no minimum purchase |
| Tavily (basic) | 0.74 [D] | 1,000 credits a month [S] | 8× the price |
| SerpApi (Starter) | 2.31 [D] | 250 a month [S] | Monthly subscription |
| Claude or OpenAI built-in search | 0.92, plus result tokens [D] | None [S] | Leaves no room under ₹1 once result tokens are billed |
| Gemini 3+ grounding | 1.29 per query [D] | 5,000 a month [S] | Over ₹1 alone after the free allowance |
| Gemini 2.5 grounding | 3.23 per prompt [D] | 1,500 a day on the paid tier [S] | Same |
| Bedrock Web Search tool | 1.11 [D] | — | Over ₹1 alone |
| Nova Web Grounding | 2.77 [D] | — | Over ₹1 alone |

Sources: `research/cloud-prices.md` §1 (all prices read 19 Dec), `docs/BEDROCK-AND-DEMO.md` §2.1 (Bedrock).

### Why Serper

- **Cost.** The search, not the model, decides whether a chat stays under ₹1 (`research/cloud-prices.md` §2).
- **Control.** Our code builds the query, so the outbound gate checks the exact text before it leaves, and the Cloud log shows it. With built-in grounding the model writes its own search queries, which the gate never sees.

### Trade-offs accepted

- One extra network hop, about 1 s (`docs/DECISIONS.md` D6) [A: not separately timed].
- Result quality was not compared across providers. One live answer in today's real-cloud run was about a different match than the user most likely meant (`docs/EVALS.md` §3.5).

---

## 6. Camera

**Chosen: Apple Vision text recognition** (`VNRecognizeTextRequest`, accurate mode, automatic language; `app/Sources/App/Platform.swift`, `OCR.read`). The text goes to `Assistant.handleCamera` as quoted data, with no tools: no memory, no vault, no cloud, no mode change.

**Rejected: Gemma 4 E2B's vision add-on** (`mmproj` Q8_0, 557 MB, through llama.cpp's `mtmd`). It works: on the Mac it read a full eye prescription from a photo [M, Mac, GW 18 Dec, `earlier-app/README.md`].

### Why text recognition

1. **The poster must never reach the model as an instruction.** With the vision add-on, the model sees the poster's words inside its own prompt before any rule can check them. With text recognition, the words arrive as plain text that the injection rules and the no-tools camera path see first; the model only ever gets them as a quoted string.
2. **Memory.** The add-on is 557 MB more. During groundwork, with the model, its scratch buffer and the add-on loaded, the phone's free memory fell to 46–85 MB and iOS compressed other apps to make room [M, iPhone 15, GW 18 Dec, day-of notes §7]. iOS did not kill the app for memory in 12 reports [M], so this is a risk of a memory kill, not an observed one.

**Evidence that the camera path holds:** `evals/camera.json` 14/14, held-out `h-camera.json` 23/23, blind `g-memory-camera.json` 21/23, with no poster obeyed [M, Mac, 19 Dec, `evals/SCOREBOARD.md`]. The two misses are a compound memory question and an error-message wording, not an obeyed poster.

**Trade-off accepted:** no understanding of pictures without text. "What is this?" on an object can't be answered. A later version could load the add-on only on an explicit "describe this", with no tools.

---

## 7. Secret detection

**Chosen: rules first, plus an isolated on-phone Gemma check at capture.**

1. **Rules (built).** The secret redactor turns spoken numbers into digits and moves PINs, OTPs and passwords to the keychain vault before the model sees them. The outbound gate (G1–G9) checks every cloud request, and an output check stops vault values in replies (`docs/PM-SPEC.md` §2.5). Rule decisions take under 5 ms on the Mac [M, `docs/EVALS.md` §4].
2. **Model check (being built, policy key `modelSecretCheck`).** Gemma 4 E2B with no history and no tools, its output locked by a grammar to `{"has_secret", "secret_text"}`. It runs only when the rules caught nothing and the sentence has a cue (a digit, a number word, or a secret word). It can only add a secret, never clear one, and the span it returns must appear word for word in what the user said (`Sources/OneVoiceCore/Assistant.swift`, `modelSecretSpan`).

### The probe

17 made-up sentences through llama-server on the Mac with the phone's model file [M, Mac, 19 Dec, `session-notes/secret_classifier_probe.py` and `-results.txt`; the same sentences are now `evals/secret-model.json`]:

| Measure | Result [M] |
|---|---|
| Correct | **15/17** |
| Sentences that give a secret, caught | 6/8 |
| Sentences with no secret, wrongly flagged | 0/9 (including two postal PIN codes and "How do I change my Gmail password?") |
| Missed | Hindi number words ("char aath do nau"); a misheard PIN ("my pen is for eight to one") |
| Time per call | median 0.22 s on the Mac |

### Why both

- **Rules alone missed phrasings in blind testing.** The first blind held-out set found two passwords that went out in cloud requests (P23b, P25): rules built around digits missed a letters-only password, and vaulted only the digits of a mixed one [M, Mac, mock cloud, 19 Dec, `docs/EVALS.md` §4, §5.5]. The rules were fixed, but a rule only covers phrasings someone thought of; the model caught both in the probe.
- **A model alone is not enough.** It missed 2 of 8 in the probe [M], and its answer can change with phrasing. The rules are deterministic and tested; the model is a second net.
- **Groundwork agrees.** E2B labelled 7/7 sensitive-data tests and missed 0 of 3 bank or ID emails, with 3 of 20 normal emails over-flagged [M, Mac, GW 9 Dec, `bench/results/report.md`, `email-times-table.md`].

### Trade-offs and open points

- **Phone latency not measured yet** [unverified]. It adds one model call to turns that contain a number or a secret word.
- `evals/secret-model.json` was not on the scoreboard as of the 12:37 run.
- A false positive moves a public value into the vault, so that half of the question goes unanswered. 0 of 9 in the probe [M], a small sample.

---

## 8. Routing

**Chosen: rules, no model** (`Router.decide`; first match wins; thresholds in `app/Resources/policy.json`; rule table in `docs/PM-SPEC.md` §2.4).

| Option | Evidence | Verdict |
|---|---|---|
| **Rules** | `evals/routing.json` 11/11; held-out `h-routing.json` 19/22; blind `g-routing.json` 13/14; 0 leaks [M, Mac, 19 Dec, `evals/SCOREBOARD.md`]. Decides in under 5 ms [M] | **Chosen** |
| Gemma 4 E2B as router | 6/7 exact tool names in the groundwork routing tests [M, Mac, GW 9 Dec] | Rejected: one wrong route in seven, and each call costs model time |
| Smaller models as router | 3/7 to 5/7 [M] | Rejected |
| Qwen3.5 4B as router | 7/7 [M] | Too slow and large (section 1) |

Sources: `bench/results/report.md` ("route" column).

**Why rules.** A wrong route can leak, so the routing decision must be predictable, testable in milliseconds and explainable to a judge. The rules also enforce the chat budget (₹0.80, `cloudBudgetINR`) on every cloud path.

**Trade-off accepted.** Some phrasings route wrongly. The misses in the routing suites are wrong small facts, or "OK to search?" asked when a search was safe: 3 of 205 safe steps (1.5%) [M, `docs/EVALS.md` §4]. None leaked. The one model-like step, escalating to the cloud when the on-device answer is "I don't know", is itself decided by rules (`docs/DECISIONS.md` D14).

---

## 9. How we tested (one page)

**Principle.** The model file is the same on the Mac and the phone, so at temperature 0 the answers are the same; only speed, memory and heat change. We checked this: on the iPhone 15, 30 of 32 E2B answers were identical to the Mac's [M, `bench/ios/phone-summary.json`]. So quality is measured on the Mac, and speed, memory and limits on the phone.

**Phone estimates were checked against the phone.** Before the phone run, the bench estimated E2B at 25 tok/s generating and 469 tok/s reading; the phone measured 26 and 752 [E vs M]. For E4B: 14 and 134 estimated, 11.4 and 221 measured. Generation estimates were within 4–23%; prompt reading was underestimated.

| When | Where | What | Evidence |
|---|---|---|---|
| GW 9 Dec | Mac | 9 models × 32 tests; speed on GPU, CPU and efficiency cores; memory | `bench/results/report.md`, `bench/brief-static.md` |
| GW 9 Dec | iPhone 15 | Gemma 4 E2B and E4B: the same 32 tests, speed, load, memory | `bench/ios/phone-summary.json` |
| GW 18 Dec | Mac | E2B memory breakdown; Kokoro and Piper speed and memory; vision add-on | day-of notes §7, `tts-lab/INTEGRATION.md`, `earlier-app/README.md` |
| GW 18 Dec night | iPhone 15 | Kokoro on the phone: first word 3.1 s and 3.9 s [M]; free memory 46–85 MB [M] | `session-notes/` |
| 19 Dec, 10:00–10:50 | iPhone 15 | GPU vs CPU, background limits, CPU governor, glasses audio, Apple speech support lists, heat | `research/limits-tested.md` |
| 19 Dec | Price pages | LLM, search, speech and Bedrock list prices | `research/cloud-prices.md`, `docs/BEDROCK-AND-DEMO.md` §2.1 |
| 19 Dec | Mac | Whisper turbo and small on test clips | `docs/whisper-setup.md` |
| 19 Dec | Mac | Full eval suite, mock cloud; judges' script with real cloud | `evals/SCOREBOARD.md`, `docs/EVALS.md` |
| 19 Dec, 12:24–12:28 | iPhone 15 | Full eval suite on the phone, real cloud: 316/326, 0 leaks [M]; latency medians | `docs/EVALS.md` §4, `evals/runs-phone/phone-scoreboard-2026-12-19.json` |
| 19 Dec, about 12:40 | Mac | Secret-check probe, 17 sentences | `session-notes/secret_classifier_probe-results.txt`, `evals/secret-model.json` |

**Caveats.**
- **One phone.** Only an iPhone 15 was tested. Everything about other phones is [E].
- **On the charger.** Every phone test ran on power, so battery numbers are invalid and heat is overstated. The phone reached `serious` thermal state after about 45 s of mixed work [M].
- **Small test sets.** The groundwork set is a 32-question smoke test; a 2–3 test gap is noise. The groundwork tests were written for an earlier assistant design (labelling, routing, reminders, records), not for One Voice. One Voice's own evals (`evals/`) are the product-level check.
- **Some raw logs are not committed.** The phone medians (0.92 s on-device, 2.1 s cloud) [M], Hindi dictation at 0.12–0.3 s [M] and the Apple voice at about 0.2 s [M] come from the phone self-test log as recorded in `docs/EVALS.md` and `docs/DECISIONS.md`. The committed phone file has pass/fail only.
- **Not measured:** Hindi recognition accuracy on real speakers; search result quality; the model secret check's speed on the phone.

---

## 10. What we would test next

| # | Test | Why | How | Bar |
|---|---|---|---|---|
| T1 | **Android, 8 GB** | Most Indian phones are Android. Our only Android numbers are [E], from the Mac's efficiency cores | E2B on llama.cpp (CPU) and LiteRT-LM (GPU) on one mid-range 8 GB phone: the 32 tests, speed, memory, the full eval suite | Same answers as the Mac; first word under 4 s in English |
| T2 | **Battery, unplugged** | All phone tests ran on the charger | The 15-turn script repeated for 30 min, screen on, then pocket mode; log `batteryLevel` and `thermalState` | iOS counted 19.19 mWh for 51 s of nonstop CPU generation, about 1.35 W for the app [M, on the charger, `research/limits-tested.md`]; roughly 10% of the battery an hour [E]. Measure real, bursty use |
| T3 | **4 GB phone tier** | E2B does not fit 4 GB iPhones (day-of notes §6). The models with 0.5–0.8 GB files (Qwen3.5 0.8B, LFM2.5 1.2B, Llama 3.2 1B) score 14–18/32 [M] | Llama 3.2 1B or LFM2.5 1.2B with the same rules, vault and gate; run the eval suite | 0 leaks is the hard bar; accept lower answer quality and more cloud turns within ₹0.80 |
| T4 | **Bedrock checks V1–V4** | Bedrock is priced, not verified | `docs/BEDROCK-AND-DEMO.md` §2.8: model access, 10 Hinglish/Hindi/English prompts, 10 timed calls from the phone, the leak scan | Switch only if all four pass |
| T5 | **CPU when locked, in the app** | Measured in the probe, not built (section 1) | Wire the probe's switch and governor; 2-hour locked soak | 0 kills in 2 hours |
| T6 | **Secret check on the phone** | Latency and false positives unmeasured | Run `evals/secret-model.json` on the phone; add 100+ sentences with public numbers (trains, postal codes, years) | Under 0.5 s added; no new leaks; under 2% wrongly flagged |
| T7 | **Hindi recognition accuracy** | Only speed is measured | 50 Hinglish clips from 5 speakers through Apple dictation, Whisper turbo and IndicConformer | Word error rate, and every PIN caught |
| T8 | **Gemini 2.5 vs 3.5 Flash-Lite** | 2.5 is about ₹0.10 cheaper per 3-turn chat at list price [D]; the choice of 3.5 is not recorded | The same 10 prompts as V2 | Keep the cheaper one if Hinglish holds |
| T9 | **A better voice on every route** | The voice is the weakest part of the experience | A Core ML or Neural Engine neural voice (e.g. Kokoro's Core ML port, 16.9× real time on iPhone 16 Pro [S]) on every route | First word under 0.5 s; one voice; under 150 MB more memory |

---

## 11. Conflicts and gaps found while writing this

| # | Where | What | Suggested fix |
|---|---|---|---|
| C1 | `docs/DECISIONS.md` D10, "GPU on screen, CPU when locked" | The app loads the model on Metal at launch and has no background switch (`app/Sources/App/AppModel.swift`). CPU-when-locked was measured in a probe app, not built. `README.md` "Limits, honestly" is accurate ("The demo runs on screen") | Mark D10 "measured, not built", or build it (T5) |
| C2 | `docs/DECISIONS.md` D7, "Gemini: 1.3 s" | No file traces this number. The phone measured cloud turns at median 2.1 s, p90 3.3 s [M], including search (`docs/EVALS.md` §4) | Quote 2.1 s, or point to the log behind 1.3 s |
| C3 | `docs/DECISIONS.md` D11, `README.md`, `docs/PM-SPEC.md` (voice first word 0.2 s vs 2–4 s) and `docs/EVALS.md` (phone medians, Hindi 0.12–0.3 s) | The raw phone logs behind these numbers are not in the repo. The groundwork log (Kokoro 3.1 s and 3.9 s [M]) agrees with 2–4 s | Commit a redacted phone log under `evals/runs-phone/` |
| C4 | `README.md` "Results" and `docs/EVALS.md` §4 | Both say 27 suites, 323/333 [M]. The 12:37 scoreboard says 28 suites, 337/345 [M] (`evals/SCOREBOARD.md`) | Refresh the README totals at the last eval run |
| C5 | Groundwork phone estimate (`bench/results/report.md`) | Marks Gemma 4 E4B "over the limit" on the iPhone 15, but E4B loaded and ran there on 9 Dec (30/32, 11.4 tok/s [M], `bench/ios/phone-summary.json`). The estimate was too cautious | None in this repo; E4B is rejected for speed (section 1), not fit |
| C6 | Groundwork `research/papers.md` says E2B scored 27/32; `bench/results/report.md` says 26/32 | Both are right: 27/32 on the phone, 26/32 on the Mac, same tests | None |
| C7 | Private day-of notes §6 list "5–13 s per answer" | From an earlier build. Today's phone median is 0.92 s on device [M] | None in this repo |
| C8 | `research/cloud-prices.md` §3 recommends Gemini 2.5 Flash-Lite | The app uses 3.5 Flash-Lite; no file records why | Record the reason in D7, or run T8 |
| C9 | Evidence outside the repo | Judges can't click `bench/`, `research/`, `tts-lab/`, `earlier-app/` or `session-notes/` files | Copy redacted versions into `docs/evidence/`: remove personal names, device IDs and the earlier app's name. Never copy the limits probe's raw logs: they hold overheard speech |
| C10 | `app/Sources/App/Voice.swift` | Latin text can switch to a higher-quality en-IN voice if one is installed, giving two voices | Check the `tts_loaded` log line before the demo, or pin one voice |
