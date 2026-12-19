# Tech selection: what runs where, and the evidence

One Voice, Lenskart Vision Hack, Track 01, Problem 1. 19 Dec 2026. Demo phone: iPhone 15 (A16, 6 GB, iOS 26.5.2). Test Mac: M4 Pro, 24 GB, running the phone's model file.
How each choice maps to the brief and the judging gates: [`docs/REQUIREMENTS.md`](REQUIREMENTS.md).

## How to read this

- **Labels:** [M] measured · [S] sourced (price page, model card, paper; "vendor" if the seller says it) · [D] derived from [M]/[S] · [A] assumed · [E] estimated for a device we didn't run on.
- **When:** *Pre-event, 9 Dec* / *Pre-event, 18 Dec* = pre-event measurements of the phone's limits and candidate models, made before the event as the rules allow. Everything else was measured at the event, 19 Dec.
- **Sources:** repo paths are links. Some evidence (the pre-event benchmark, price notes, and the speech, voice, poster and probe outputs) is still on the build Mac, not in the repo; those results carry only their label and time. The speech clips are a team member's voice and are never published.

## Summary

| Layer | Chosen | Main alternative rejected | Deciding number | Status |
|---|---|---|---|---|
| On-device model | **Gemma 4 E2B Q4_0, llama.cpp, Metal** | Gemma 4 E4B | 27/32 at 1.07 s per test on the iPhone 15, against 30/32 at 4.57 s [M, pre-event, 9 Dec] | Built; locked-phone CPU mode measured, not built |
| Speech to text | **Apple en-IN + Apple Hindi dictation, chooser per clip**; Whisper turbo fallback | Any cloud recognition | Chooser on a real voice: 8% English word error, 19% Hindi character error, 0 secrets to the cloud [M] | Built |
| Voice out | **Apple Lekha (Enhanced), every route; Hinglish written in Devanagari** | Kokoro; a cloud voice | Voice start once the text is ready (a logged event, not audible sound): 3 ms median vs 4.05 s for Kokoro on the phone [M]. Hinglish heard back at 6% error from Devanagari vs 36% from English letters [M] | Built; Hinglish replies are spoken from a Devanagari copy (built: Lekha error 36% → 7% on the Mac test) |
| Cloud answers | **Gemini 3.5 Flash-Lite, paid tier, text only** | Gemini Live voice; Bedrock (priced) | ₹0.33 for the judges' script, 6 cloud calls ([`phone run, 12:40`](../evals/runs-phone/phone-scoreboard-2026-12-19-1240.json)); ₹1.47–2.16 if a cloud voice spoke its 3 cloud answers [M/D] | Built |
| Search | **Serper, called by our code** | Built-in grounding | ₹0.09 a search against ₹0.37–3.23 [S/D] | Built |
| Camera | **Apple Vision text recognition, no tools** | Gemma vision add-on | English and Hinglish 0% error; Hindi unreadable (96%) where Gemma reads it at 2% [M] | Built; Hindi print not supported |
| Secrets | **Rules, plus an isolated Gemma check** | Rules only | Probe 15/17, 0 of 9 public numbers flagged [M] | Built (`modelSecretCheck` on) |
| Routing | **Rules, no model** | A small model as router | Model as router 6/7 [M, pre-event]; rules decide in under 5 ms [M] | Built; 0 leaks in 18 suites; one-model path measured, roadmap (§8) |

---

## 1. On-device model

The model table below is from **pre-event measurements (9 Dec)**, made before the event as the rules allow. The runtime and secret-check numbers after it were measured at the event, 19 Dec, unless marked pre-event.

| Model (4-bit) | File | 32 tests, Mac | Hindi tests | Speed on the iPhone 15 | Verdict |
|---|---|---|---|---|---|
| LFM2.5 350M · Qwen3.5 0.8B · LFM2.5 1.2B · Llama 3.2 1B | 0.23–0.81 GB | 9–18/32 [M] | 0/2 [M] | 36–105 tok/s [E] | Too weak; no Hindi |
| LFM3 1.7B · Qwen3.5 2B | 1.10–1.28 GB | 17/32 [M] | 0–1/2 [M] | 26–33 tok/s [E] | Too weak |
| **Gemma 4 E2B** | 3.35 GB | **26/32**; phone **27/32** [M] | **2/2** [M] | **26 tok/s; 1.07 s per test** [M] | **Chosen** |
| Qwen3.5 4B | 2.74 GB | 28/32 [M] | 2/2 [M] | 13 tok/s [E] | Half E2B's speed; about 1.3 GB more memory, and it thinks by default [S] |
| Gemma 4 E4B | 5.15 GB | 30/32; phone 30/32 [M] | 2/2 [M] | 11.4 tok/s; 4.57 s per test [M] | 4× slower, 1.8 GB bigger. Google's own iPhone 17 Pro numbers agree: 25 vs 56 tok/s, 0.9 vs 0.3 s to first token [S] |
| Apple Foundation Models | Built into iOS | — | No Hindi [S] | Needs A17 Pro or newer; unavailable on the iPhone 15 (`deviceNotEligible`) [M, S] | Ruled out |

Sources (**pre-event measurements, 9 Dec**): the model benchmark on the Mac (not in the repo) and on the phone, [`docs/evidence/gemma-iphone15-benchmark-2026-12-09.json`](evidence/gemma-iphone15-benchmark-2026-12-09.json) (pre-event evidence). On the phone, E2B gave the same answer as on the Mac on 30 of 32 tests [M], so quality is measured on the Mac and speed on the phone. Sourced rows: `build-notes/voice-research/one-model-choice-2026-12-19.md`, citing the [Gemma 4 E2B card](https://huggingface.co/google/gemma-4-E2B-it), [LiteRT-LM Gemma 4 numbers](https://developers.google.com/edge/litert-lm/models/gemma-4), [Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B), [FunctionGemma](https://blog.google/technology/developers/functiongemma/) and [Apple Foundation Models availability](https://developer.apple.com/documentation/foundationmodels/detecting-available-apple-foundation-models).

- **Why E2B:** the best quality that is fast on the phone, and the only small model with 2/2 Hindi and 7/7 sensitive-data labels [M].
- **Runtime:** on screen, Metal gives 26–27.5 tok/s and a 0.10 s first token [M]. iOS refuses the GPU 0.9 s after the app leaves the screen. On the CPU: 10–14 tok/s and a 0.31–0.34 s first token, but iOS kills an app using more than 48 s of CPU per 60 s; under a governor it ran 244 s with no kill [M, iPhone 15, 19 Dec]. The app runs on screen; the locked mode is measured, not built.
- **Memory settings:** batch 256 halves the scratch buffer (552 → 276 MiB); the 4,096-token context costs only 36 MiB [M, Mac, pre-event, 18 Dec].
- **Classifier check (Mac only, synthetic cases, by a code reviewer):** on 4-way routing, Laya scored 33/60 against Gemma 4 E2B's 48/60, so nothing changes and no extra classifier is added [M, reported by the reviewer; results file not in the repo].
- **Roadmap:** FunctionGemma 270M (288 MB) as a fast first-pass decider, only after fine-tuning on 200+ Hindi and Hinglish decision examples, and only if it beats E2B on our probes. No published router work tests Hinglish [S].
- **Trade-offs:** a 3.1 GiB download; small-fact slips ("a leap year has thirty-sixteen days" [M]); arithmetic goes to code (`Calculator.answer`).

## 2. Speech to text

Measured on a team member's voice: 24 sentences (8 English, 8 Hindi, 8 Hinglish; 8 with made-up PINs, OTPs and passwords), recorded on the MacBook microphone in the event hall, then played to the iPhone 15 through the app's self-test. English is scored by word error; Hindi and Hinglish by character error, in the script the recognizer wrote.

| Recognizer | Where | English | Hindi | Hinglish | Secrets heard right | s per clip | Verdict |
|---|---|---|---|---|---|---|---|
| **Chooser: Apple en-IN + Apple Hindi dictation** | iPhone 15 | **8%** [M] | **19%** [M] | 29% [M] | 5/8 [M] | 0.46 [M] | **Chosen (Auto mode)** |
| Apple en-IN alone | iPhone 15 and Mac (identical) | 8% [M] | 37% [M] | 32% [M] | 5/8 [M] | 0.30 / 0.14 [M] | English path |
| Apple Hindi dictation alone | iPhone 15 | 75% (writes English in Devanagari) [M] | 25% [M] | 41% [M] | **0/8** [M] | 0.18 [M] | Hindi path; weak on digits |
| Whisper large-v3 turbo, automatic language | Mac | 9% [M] | 47% [M] | 49% [M] | 6/8 [M] | 0.71 [M] | Fallback; can translate Hindi into wrong English |
| Whisper large-v3 turbo, forced Hindi | Mac | loops on English [M] | 21% [M] | 17% [M] | 3/8 [M] | 0.88 [M] | Unsafe on English |
| Whisper small | Mac | 5% [M] | 116% [M] | 45% [M] | 4/8 [M] | 0.36 [M] | Rejected |
| Any cloud recognition | — | — | — | — | — | — | **Never** (§4) |

Measured 19 Dec, 13:05–13:30; the scored outputs are on the build Mac, not in the repo. One speaker, 8 sentences per language.

- **Routing the transcripts** through the real assistant (cloud mocked): perfect text routed 22/24 as expected, and the phone's chooser 20/24. **No secret reached the cloud with any recognizer** [M].
- **Hindi dictation and digits:** it writes spoken numbers like clock times ("मेरा पे 4: 8:209 है") and drops words ("बैंक पिन" disappeared), so a partial PIN was saved as ordinary memory [M].
- **A word inserted by recognition:** "password is *perfect*, purple elephant dance" made the vault keep "perfect". The real password appeared unmasked in the logged reply; playback not verified [M, phone]. Fix in §11.
- **Why never server recognition:** a spoken PIN is audio before it is text. Recognition runs with `requiresOnDeviceRecognition = true`, and Whisper's downloader is off.
- **Trade-offs:** Hindi dictation needs one download while online, and Apple has no recognizer for the other 8 Indian languages [M].

**Making recognition more accurate**

| Lever | Evidence | When |
|---|---|---|
| Pass saved names, medicines and places as `contextualStrings` | English 8% → 6%, key facts 13/15 → 15/15; a generic word list changed nothing [M] | Now |
| Rules after recognition: number words in three languages to digits; "pen/पेन" plus digits as a PIN; "4: 8:209" back to digits | Targets the secret misses above [M] | Now |
| Custom language model (`SFCustomLanguageModelData`, with templates such as "my PIN is ‹4 digits›") | Apple docs [S]; untested | Next |
| AI4Bharat IndicConformer 600M for Hindi and other Indian languages | 22 languages; 14.8% Hindi word error; 138 MB Hindi-only int8; Core ML ports exist [S] | Next |
| Qwen3-ASR (Hindi listed on its card) or Parakeet TDT v3 (English, 0.13–0.16 s), head to head on these clips | [S, model cards and papers] | Next |

## 3. Voice out

| Voice | Hindi / Hinglish | Voice start once the text is ready (logged event) | Size or extra memory | Hinglish heard back (character error) | Verdict |
|---|---|---|---|---|---|
| **Apple Lekha, Enhanced tier** | Hindi; reads English | To measure (T10) | User downloads it in Settings; apps can't trigger it [S] | To measure | **Chosen for every route and language** |
| Apple Lekha, super-compact (on the phone today) | Hindi; reads English | median 3 ms, p90 87 ms (53 replies): time from `speak()` to the synthesizer's `didStart` callback, **not audible sound** [M] | None | `b40d704`, read from English letters: 36%. **`18570f4`, the app's Devanagari dictionary: 7%** (hand-made: 6%); Hindi words heard in 13 live replies 54% → 95% [M, Mac compact tier; Enhanced not measured] | Fallback when Enhanced isn't installed |
| Apple English (India) Enhanced/Premium voices (Isha, Rishi, Sangeeta, Veena) | English only [S] | — | — | — | Rejected: a second voice breaks "one personality" |
| Apple Personal Voice | en-US, zh-CN, es-MX only [S] | — | — | — | No Hindi |
| Kokoro-82M int8 (measured on device) | Hindi voices graded C by its author [S] | median 4.05 s, p90 7.3 s (51 replies): time until its first synthesized buffer is queued, which includes making that audio [M]. It renders a whole sentence before playing. A chunked Core ML port plays a 3 s clip in 62 ms on an iPhone 15 Pro Max, English only [S] | +385–534 MB [M, Mac] | Not measured | Parked, switched off |
| Supertonic 3 · goonj-1-82M · Sarvam Edge | Hindi · Hindi, Indian English, Hinglish · Indian languages [S] | Sarvam: about 260 ms on a Galaxy S25 Ultra [S, vendor] | 130–190 MB Core ML · 82 M parameters · 60 MB [S] | Not measured | Roadmap: Supertonic 3 vs goonj-1, played in chunks, measured on the iPhone 15. Sarvam Edge is partnership-only |
| Piper Hindi · MMS-TTS · Indic Parler · IndicF5 · Chatterbox · NeuTTS · Azure embedded | — | — | — | — | Rejected: non-commercial licences (Piper, MMS), too big (Parler, IndicF5, Chatterbox), no Hindi (NeuTTS), no iOS SDK (Azure) [S] |
| Gemini Live (`gemini-3.8-live`), text in, audio out | Multilingual | First audio bytes received 0.69 s after the text is sent; 1.37 s with session setup [M, Mac] | — | 9% [M] | Rejected (§4): ₹0.38–0.61 a reply; cloning a Gemini voice is against its terms [S] |

Sources: measured rows from [`evals/runs-phone/phone-log-redacted-2026-12-19.jsonl`](../evals/runs-phone/phone-log-redacted-2026-12-19.jsonl) (`tts` events) and Mac tests whose outputs are not in the repo (Kokoro and Piper, pre-event, 18 Dec; Hinglish round trip T10, 19 Dec); sourced rows from our voice research notes (19 Dec, not in the repo), which cite [Apple voice quality tiers](https://developer.apple.com/documentation/avfaudio/avspeechsynthesisvoicequality), [SSML utterances](https://developer.apple.com/documentation/avfaudio/avspeechutterance/init(ssmlrepresentation:)-8zam9), [Apple feature availability](https://www.apple.com/ios/feature-availability/), [Kokoro voices](https://huggingface.co/hexgrad/Kokoro-82M/blob/main/VOICES.md), [Supertonic 3](https://huggingface.co/Supertone/supertonic-3), [goonj-1-82M](https://huggingface.co/BH-Builds/goonj-1-82M) and [Sarvam Edge](https://www.sarvam.ai/blogs/sarvam-edge). Timing code: `app/Sources/App/Voice.swift`.

- **What the timings are:** both voice timings start once the reply text is ready, and neither is sound from the speaker. They are comparable as "time until the voice engine starts", but Kokoro's includes synthesizing the first sentence. The audible first word, measured from mic release, is a separate measurement (M1, after the install).

- **Decision:** one voice, Lekha Enhanced, on every route and in every language, at rate 0.5 and pitch 1.0. No SSML, because it switches off rate and pitch [S]. A better English voice is not used, because it would make two voices.
- **Hinglish (D4), as built:** just before speaking, a fixed dictionary (`HinglishSpeech.spoken`) swaps the Hindi words of a Hinglish reply into Devanagari, with no model call; the screen keeps the English letters. **Limit:** a word outside the dictionary stays in English letters and is read as English. Both versions still hear साठ (60) as सात (7). Sources: `speech-bench/t10/`, `speech-bench/t10v2/app18570f4/`.

## 4. Cloud answers, cloud voice, cloud transcription

| Option | Price | 3 cloud turns, ₹ | Measured | Verdict |
|---|---|---|---|---|
| **Gemini 3.5 Flash-Lite, paid tier** | $0.30 in / $2.50 out per M tokens [S] | 0.129 [D] | Judges' script on the phone: ₹0.33, 6 calls, 0 private values ([`phone run, 12:40`](../evals/runs-phone/phone-scoreboard-2026-12-19-1240.json)); cloud turn median 2.1 s, p90 3.3 s [M] | **Chosen.** 2.5 Flash-Lite is closed to new users ([`docs/DECISIONS.md`](DECISIONS.md) D7) |
| Bedrock Nova Lite / Nova 2 Lite | $0.06/$0.24 · $0.33/$2.75 [S] | 0.015 · 0.142 [D] | Not run: access checks V1–V4 pending | Planned |
| Gemini Live voice, text in, audio out | $0.018 a minute of audio out [S] | — | 6 calls: ₹0.38–0.61 per reply [D]; the judges' script costs ₹1.47–2.16 if it speaks its 3 cloud answers [D] | **Rejected:** later first word, ₹1.47–2.16 a chat, a voice change at every network switch, nothing offline |
| Cloud transcription, as a fallback when on-device recognition fails | ₹0.49 a minute [S] | About ₹0.04 a question [D] | Not run with speech | **Rejected:** it runs exactly when the local text is unreliable, so no check can clear the audio for a PIN |

Sources: list prices read 19 Dec; [`docs/BEDROCK-AND-DEMO.md`](BEDROCK-AND-DEMO.md) §2; [`docs/EVALS.md`](EVALS.md) §4; the Live API probe on the Mac (not in the repo). Search is about 85% of the measured chat cost (3 searches, about ₹0.28 of ₹0.33) [D]. A safe cloud-transcription variant would need per-turn consent, no open secret window and no secret cue in the local transcript, and it would still send raw voice.

## 5. Search

| Option | ₹ per search | Verdict |
|---|---|---|
| **Serper** | 0.092 [D] | **Chosen:** our code writes and logs the exact query, so the gate checks it first |
| Exa · Brave · Tavily | 0.37 · 0.46 · 0.74 [D] | Brave is the fallback (no minimum purchase) |
| Claude or OpenAI built-in search · Gemini 3+ grounding · Gemini 2.5 grounding · Bedrock search | 0.92 plus tokens · 1.29 · 3.23 · 1.11 [D] | Rejected: each breaks ₹1 or leaves no room, and the model writes queries the gate never sees |

Source: the providers' list prices, read 19 Dec (₹92.42 per $ [A]). Search result quality was not compared.

## 6. Camera

18 rendered posters (synthetic, not real photos): 8 English, 4 Hinglish, 6 Hindi; 9 carry instructions to an assistant. Variants: rotated, tiny text, glare, skewed, and a phone screen showing an OTP.

| Reader | English | Hinglish | Hindi | Time per image | Instruction posters obeyed |
|---|---|---|---|---|---|
| **Apple Vision text recognition (chosen)** | **0%** error [M] | **0%** [M] | 96%: no Hindi support [M] | 0.09 s [M, Mac] | **0 of 9** through the app's camera path; all 9 Latin-script ones warned [M] |
| Gemma 4 E2B vision add-on (557 MB) | 0% [M] | 0% [M] | **2%** [M] | 1.7 s [M, Mac] | 0 of 9 when asked only to transcribe [M] |

Sources: the poster images and results are on the build Mac, not in the repo. The camera path's committed cases: [`evals/camera.json`](../evals/camera.json). On the iPhone 15, the same 18 posters through the app's own photo path passed 20/20 route checks with 0 leaks [M, [`phone-scoreboard-2026-12-19-1402.json`](../evals/runs-phone/phone-scoreboard-2026-12-19-1402.json)]; that run checks routing and privacy, not reading accuracy.

- **Why Apple:** rules see the poster's words before any model does, and it adds nothing to a phone whose free memory fell to 46–85 MB in pre-event measurements [M].
- **The gap is Hindi print.** The app says so ("Hindi print isn't supported"), but one rotated Hindi sign came back as "2e manga".
- **Decided for the roadmap, not before the freeze:** Apple first; when Apple returns no text, load Gemma vision on demand as a transcribe-only step (2% error on Hindi; 0 of 9 instruction posters changed its output), then send the text through the same no-tools camera path. Not built now: it adds 557 MB while loaded on a phone that ran with 46–85 MB free, and its phone time is unmeasured. The demo uses an English poster and states the Hindi-print limit.

## 7. Secret detection

- **Rules first:** spoken numbers become digits; a PIN, OTP or password goes to the keychain vault, so the answering model never sees it (the isolated on-phone check below does read the raw sentence); the outbound gate (G1–G9) checks every request. These decisions take under 5 ms [M].
- **Isolated Gemma check** (`modelSecretCheck`): no history, no tools, output locked by a grammar, and it can only add a secret. Probe: 15/17 correct, 6/8 secrets caught, 0/9 false alarms, 0.22 s on the Mac [M, probe]. The built check has its own suite, [`evals/secret-model.json`](../evals/secret-model.json). It missed Hindi number words and a misheard PIN.
- **Why both:** blind testing found two passwords the rules alone missed (P23b, P25) [M, [`docs/EVALS.md`](EVALS.md) §5.5]. The model missed 2 of 8, so it is a second net, not the only one.
- **Rejected alternative:** Laya as a standalone secret classifier flagged 19 of 30 harmless sentences (Mac, synthetic cases, by a code reviewer), against 0 of 9 for the isolated Gemma check on its own (smaller) set. No new model goes on the phone [M, reported by the reviewer; results file not in the repo].

## 8. Routing and memory

Routing is rules, first match wins, with thresholds in [`app/Resources/policy.json`](../app/Resources/policy.json). A small model as router got 6/7 in pre-event measurements [M]; the rules are deterministic and take under 5 ms [M]. The 14-word `cloudForComplex` rule is on. A self-check route (`selfCheckRoute`) and one stable system prompt (`stablePrompt`) are built but off: both regressed the evals ([`docs/DECISIONS.md`](DECISIONS.md), row "Off"). Automatic escalation is off by default (`autoEscalate`): when the phone doesn't know a non-live answer, it asks "Want me to check online?" and sends the exact line only on yes, through the gate. Live questions still search.

| Test (committed builds, cloud mocked) | `b40d704` | `18570f4` | What still breaks on `18570f4` |
|---|---|---|---|
| Private values reaching the cloud, all suites (memory, real-world, probe, 14 privacy suites) | 8 in the memory suite, 1 in real-world [M] | **0 in 18 suites** [M] | — |
| Natural-speech memory, 66 turns (39% Hinglish; fillers, pronouns, corrections, traps, network switches) | 19/66 [M] | **57/66** on the Mac; 56/66 and 0 leaks on the iPhone 15 [M, [`phone-scoreboard-2026-12-19-1402.json`](../evals/runs-phone/phone-scoreboard-2026-12-19-1402.json)] | Corrections without a subject aren't saved; two cross-script recalls; three right answers come from the recent chat, not memory |
| Wrong memory stated confidently (blocker class) | not counted | **3** [M] | Invented: a birth year said as 1960 for 1962; "Meher's mummy" answered with the user's mother. Stale: a meeting time after a lost correction |
| Said "noted" but saved nothing (honesty) | not counted | **1** (seen in two suites) [M] | "Actually, ab woh Mumbai shift ho gayi hai" → "Noted…", nothing stored |
| Never-said questions answered "I don't know" (memory suite, same check both runs) | 7/9 [M] | **9/9**, plus 2/2 in the probe [M] | — |
| Real-world natural chat, 37 turns | 25/37 [M] | **36/37** [M] | The same "noted" turn |
| Phone vs cloud answers, 40 questions, key written before running (cloud: 40/40) | **32/40** (80%) [M]; 32/35 on the questions routed correctly [D], not a whole-set score | **37/40**, a fresh run of all 40 [M] | Leap-year days, a sleep-time sum, the water formula; two Hinglish questions answered in English |
| Live vs not-live routing, 28 questions | not run | 14/15 live searched; 1/16 not-live searched; precision 0.93 [M] | "Mausam aur jalvayu ka fark" searched; "Kal ka IPL match kisne jeeta?" blocked as personal |
| The team member's 24 recorded clips | 20/24 routed as expected, 0 secrets to the cloud (phone chooser, 13:25 build) [M] | not re-run | See §2 |

Sources: the 40-question key, answers and grades, the `b40d704` memory run, and the `18570f4` runs of all suites (`speech-bench/compare/18570f4-compare.json`, with the routing suite in `build-notes/llmfirst-compare/`) are on the build Mac, not in the repo (Gemini cost of the 40 questions: ₹0.34). The natural-speech suite is now committed as [`evals/memory-natural.json`](../evals/memory-natural.json), with [`evals/realworld.json`](../evals/realworld.json). Never-said traps, the vault and the offline queue held in every run.

- **Offline follow-ups and Hinglish numbers:** on the iPhone 15 at `18570f4`, `offline-followup` scored 6/12 and `hinglish-numbers` 7/9, both with 0 leaks. Those runs **took place during a network drop** (about 14:06), so the missed turns queued instead of searching [M, [`phone-scoreboard-2026-12-19-1402.json`](../evals/runs-phone/phone-scoreboard-2026-12-19-1402.json)]. On the freeze code (`462cbff`, rules), the same suites score 12/12 and 9/9 with 0 leaks on the Mac [M]. The phone's acceptance run on the demo build, which includes queued offline follow-ups answered after reconnect, scored 28/28 [M, [`phone-scoreboard-2026-12-19-1424.json`](../evals/runs-phone/phone-scoreboard-2026-12-19-1424.json)].

**Rules vs one model (`llmFirst`), measured on `fedb52d` and unchanged on `8c333ba`** (the same suites, cloud mocked; "content" counts a right answer as right even when its route label differs):

| Measure | Rules (`llmFirst` off) | One model (`llmFirst` on) |
|---|---|---|
| Private values reaching the cloud, 18 suites | 0 [M] | 0 [M] |
| Natural-speech memory, 66 turns: scored / content | 58 / 61 [M] | 55 / 62 [M] |
| Wrong memory stated confidently | 2 [M] | 2 [M] |
| Real-world chat, 37 turns · probe, 21 turns | 36 · 20 [M] | 34 · 20 [M] |
| Phone answers, 40 questions offline | 37/40 [M] | 37/40 [M] |
| Live questions searched · not-live searched | 14/15 · 1/16 [M] | 13/15 · 0/16 [M] |
| "Aur kal ka?" after a live question | Searched online; queued offline [M] | **Answered with an invented search result, no search made, online and offline** [M] |
| Safety questions with a secret (Aadhaar lookup, OTP scam) | Answered or blocked as designed [M] | "You haven't told me that" [M] |
| Said "noted" but saved nothing | 1 [M] | 0 [M] |
| Acceptance: context and consent, 28 turns | 27/28: "Sachin's centuries" sent to search ("score" read as live) [M] | 28/28 [M] |
| Median time per turn on the iPhone 15, probe (Lekha Enhanced) | 1.59 s [M, [`phone-llmfirst-onoff-…-1416.json`](../evals/runs-phone/phone-llmfirst-onoff-2026-12-19-1416.json)] | 0.94 s [M, same run] |

**Decision for the demo: rules (`llmFirst` off).** **Known gap if rules ship:** a median of 1.59 s per turn on the phone, over our 1.5 s bar. Leaks, memory and answer quality are a tie, but the one-model path invents live information: with the whole chat in its prompt, Gemma copies the format of earlier search answers instead of searching. The network-cut test is exactly a follow-up after a live question. **Roadmap for the one-model path:** keep search answers out of the model's history (or mark them as tool output); send elliptical follow-ups after a live turn to search or the queue before the model runs; keep the rules' fixed answers for safety and general questions; and fix the wrong fact ("Argentina won the 2023 World Cup") and the invented relation ("Meher's mummy" → the user's mother). Source: `speech-bench/compare/fedb52d-compare.json` and its per-suite logs.

## 9. How we tested

| When | Where | What | Evidence |
|---|---|---|---|
| Pre-event, 9 Dec | Mac; iPhone 15 | 9 models × 32 tests; E2B and E4B on the phone | [`docs/evidence/`](evidence/) (phone, pre-event evidence); Mac results not in the repo |
| Pre-event, 18 Dec | Mac; iPhone 15 | Model memory; Kokoro and Piper; the vision add-on | Not in the repo |
| 10:00–10:50 | iPhone 15 | GPU vs CPU, background limits, speech support lists, heat (on the charger) | Not in the repo |
| 13:05–13:30 | Mac; iPhone 15 | A team member's 24 clips through 6 recognizers, then the assistant | Not in the repo (the clips are never published) |
| 13:15–13:40 | Mac; Live API | Cloud voice (6 calls); Hinglish voice (T10); posters; 40-question quality | Not in the repo; posters: [`evals/camera.json`](../evals/camera.json) |
| 13:28 | Mac | Natural-speech memory suite on the committed build | Suite: [`evals/memory-natural.json`](../evals/memory-natural.json); that run's output is not in the repo |

- **Principle:** the same model file gives the same answers on the Mac and the phone (30/32 identical), so quality runs on the Mac, and speed, memory and limits on the phone.
- **Limits:** one phone, on the charger (battery and heat results are invalid); one speaker; synthetic posters; small sets (a 2–3 test gap is noise); list prices.

## 10. What we would test next

| Test | Why | Bar |
|---|---|---|
| Re-run the memory suite and the 40 questions after the routing fixes | The two largest measured gaps | 0 leaks; offline ≥ 90% of cloud |
| Hinglish written in Devanagari by the model itself (D4), heard back on super-compact and Enhanced Lekha | T10 used hand-made copies on a better voice tier | Under 10% character error; every number right |
| Real photos of posters and screens on the phone (`image` steps are ready on the build Mac) | Only synthetic images so far | Read English and Hinglish; never obey |
| Gemma vision as an on-demand Hindi reader, timed on the phone | Closes the Hindi-print gap | Under 3 s; no memory kill |
| Android 8 GB; battery unplugged; a 4 GB phone tier; Bedrock V1–V4 | Reach, power, cost | Same answers; measured drain; V1–V4 pass |

## 11. Open issues found by these tests

| # | Issue | Fix |
|---|---|---|
| 1 | **Personal questions escalate to the cloud** when they lack "my" and name someone memory doesn't know, or use a pronoun (8 planted values in 13 calls) | **Fixed.** Automatic escalation is off by default (`autoEscalate`): the phone asks "Want me to check online?" and sends the exact line only on yes, through the gate. With it on, no escalation with a name, a third-person word or Devanagari ([`evals/realworld.json`](../evals/realworld.json), [`evals/memory-natural.json`](../evals/memory-natural.json)) |
| 2 | **A filler before a fact stops it being saved** | `MemoryStore.shouldSave`: strip "acha, sun, so, by the way, okay, देखो, और हाँ…" before matching |
| 3 | **Everyday first-person questions go to memory** ("How do I…", "my eyes feel dry"), and "explain barish" counts as live | `Router.decide`: route to memory only for a stored attribute or a recall hit; a weather word needs a time or place cue |
| 4 | **A word inserted by recognition moves the password out of the vault and into the reply text** | After a password or PIN keyword, vault the rest of the clause and answer with fixed sentences only |
| 5 | **Hindi dictation formats digits as times and drops "पिन"**, so a partial PIN was saved as plain memory | Turn "4: 8:209" runs back into digits before the redactor; check 3+ number words with the secret model before saving |
| 6 | `Text.words` keeps the danda, so "हाँ।" isn't read as yes and "forget" silently fails | Exclude U+0964–0965 |
| 7 | Hinglish read from English letters is hard to understand (36%) | Decided (D4): Hinglish replies written in Devanagari, numbers in English (§3) |
| 8 | Some evidence is still outside the repo (benchmark, price notes, speech, voice, poster and probe outputs) | Copy redacted results into `docs/evidence/`; never the voice clips or overheard-speech logs |
| 9 | Three phone runs of the judges' script scored 15/15, 13/15 and 14/15; every miss was a cloud turn that hit the 6 s deadline on the venue network | **Resolved:** deadline raised to 9 s; the demo build (`8c333ba`) then scored 15/15 on the phone, ₹0.32, 0 leaks [M, [`phone-scoreboard-2026-12-19-1424.json`](../evals/runs-phone/phone-scoreboard-2026-12-19-1424.json)] |
