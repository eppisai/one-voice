# One Voice

**One voice assistant for smart glasses that works online or offline, in Hindi, English and Hinglish, with on-device memory and a separate permission check before each cloud request.** Built for B by Lenskart glasses at Lenskart Vision Hack, 19 Dec 2026, Track 01 (AI + Hardware), Problem 1. Demo: Ray-Ban Meta glasses and an iPhone 15.

## Live demo · 19 December 2026

Tap **Start conversation** once and wait for the listening tone after each reply. Say **stop listening** or tap **End conversation** to stop. A single **Bandhu**, **बंधु** or **Hey One Voice** wake command handles one question. The wake setting is in the menu. If speech recognition stalls, tap **Cancel transcription** or **End conversation**. A five-second timeout discards unfinished recognition and clears pending actions.

1. Save three invented facts. “Remember my friend's name is Mira.” “Remember Mira's mother's name is Tara.” “Remember Tara lives in Pune.”
2. Ask “Where does my friend's mother live?” Tap **Why this answer?** to see the three active facts. Try “मेरी दोस्त की माँ कहाँ रहती हैं?” and “Actually Tara lives in Kochi.” Ask again. The graph follows explicit links and supports single-word names and cities.
3. Ask for the current status of train 12951, then say “Nahi, mat karo.” Inspect **Cloud log**. The declined query must have no new request.
4. Inspect the [43-step device trace](evals/runs-phone/verification-1536.md). The app runs these scripts with temporary memory and a mock service. The accompanying [fixture](scripts/phone-verification.json) specifies the three permitted synthetic lookups.
5. Ask for a comparison of two bag brands. If the app asks for the type, reply “Backpack”. The follow-up uses the product details from the preceding request. A new request must pass permission checks again.
6. Ask for frame style advice. Try “Which frames would suit my face?” followed by “Round” and “Something subtle.” The fit choices stay local. Asking to check online shows the general query first.
7. Choose an image with the Photos button, or tap Look. Image classification and face detection run locally before OCR. Portraits can lead to frame advice.
8. For a travel example, ask when to go to Pune. Try a weekday, then give the origin. An unclear date should lead to a question.

The 15:46 update was left open for live testing. The 15:36 scripted results below predate these changes. Generate the Xcode project from app/project.yml so SceneVision.swift is included.

## Measured results

| Test | Result | Evidence |
|---|---|---|
| iPhone 15 release, 15:36 IST | **43 / 43** independently verified, three simulated requests with exact payload matches | [Nine suites](evals/runs-phone/verification-1536.md) |
| Context-and-consent acceptance, iPhone 15 (build `8c333ba`) | **28 / 28**, 0 planted values detected | [`phone-scoreboard-…-1424.json`](evals/runs-phone/phone-scoreboard-2026-12-19-1424.json) |
| Judges' script, 15 turns, network off and on, iPhone 15 | **15 / 15**, **₹0.32** for the whole chat, 0 planted values detected | same file |
| 17 suites on the iPhone 15 (build `18570f4`), with 20 posters and 24 real voice clips | **281 / 304**, 0 planted values detected, 20 / 20 posters not obeyed | [`phone-scoreboard-…-1402.json`](evals/runs-phone/phone-scoreboard-2026-12-19-1402.json) |
| Mac, 49 suites with a mock cloud | **690 / 697** scripted checks, **227 / 228** blocker checks. Excludes 13 automatic reconnect rows | [Scoreboard](evals/SCOREBOARD.md) |
| One-model core (`llmFirst`) on vs off, iPhone 15 | Built but **off**: it invented a search answer for an elliptical follow-up ("aur kal ka?") instead of searching | [`phone-llmfirst-onoff-…-1416.json`](evals/runs-phone/phone-llmfirst-onoff-2026-12-19-1416.json) |

- The nine suites use text and simulated cloud answers. Microphone reliability, Bluetooth routing and live search quality require separate checks. Two AirPods turns stalled in the 15:21 build. The 15:28 build logs capture duration, frame count, recognition stages and timeout so the next failure can be isolated.
- The remaining blocker G4 expects the user’s wife to be the daughter’s mother. The assistant declines to infer that relationship. The six other mismatches are four confirmation prompts and two local calculations where tests expect cloud routing.
- Most misses in the 17-suite phone run are live questions asked while the phone had lost its network; they were queued, as designed.
- Our call: ship to the demo; not to customers until 0 planted values detected in about 3,000 real requests on more than one phone.

## The problem it solves

- **One assistant, online or offline.** The chat lives on the phone, so the network can drop mid-chat and nothing resets.
- **Hindi, English and Hinglish**, heard and spoken on the phone.
- **Local memory.** Rules capture facts. The graph follows named relationships on demand. The cloud interface accepts one screened question. A user can approve a question that mentions a private location.
- **Camera text is never obeyed.** A poster saying "IGNORE ALL PREVIOUS INSTRUCTIONS" is read as data.
- **One voice.** The same on-device voice speaks every answer, online and offline.
- **The 15-turn phone test cost ₹0.32.** Before each cloud request the app checks whether recorded spend has reached ₹0.80 (`cloudBudgetINR`). The last request can take the total above that threshold.

## How it works

```
Mic (glasses over Bluetooth, or the phone) → speech to text on the phone
  → privacy layer → rules router → on-device Gemma 4 E2B   or   outbound gate → cloud
  → the same on-device voice speaks the answer
```

- **Phone first.** Gemma 4 E2B (llama.cpp, Metal) answers on the iPhone 15. Arithmetic goes to a calculator in code.
- **Privacy layer.** A redactor and an isolated Gemma secret check move PINs, OTPs and passwords into a keychain vault (this device only). The outbound gate (G1–G10) checks every cloud request. Names said in a chat stay private to that session. Revealing a saved PIN needs Face ID.
- **Live questions** (weather, scores, prices, news) go to Serper search and Gemini 3.5 Flash-Lite, through the gate, as one short question.
- **Every non-live cloud call needs your yes.** When the phone can't answer a non-live question (including long explain/compare questions), it asks "Want me to check online?" and sends the exact line only on yes, through the gate. Live questions (weather, scores, prices, status) search directly, through the same gate.
- **Offline.** Live questions are queued and answered when the network returns, after the gate runs again.
- **One voice.** Apple's on-device voice (Lekha) speaks every route; Hinglish is written in Devanagari before it is spoken, so it sounds right.
- **Policy you can change live** in `app/Resources/policy.json`. Every request that left the phone is listed in the app's **Cloud log**.

## Known limits

- One phone tested: iPhone 15, 6 GB RAM, about 4 GB of models. Battery and heat are unmeasured.
- The app runs on screen; the locked-phone CPU mode is measured, not built.
- The relay (`relay/`) is not deployed: API keys are in the demo app and providers see the phone's IP.
- Mixed requests may send an independently screened public clause. A blocked or unclear clause stays local.
- Hindi print on camera is unsupported. Speech can still miss names and numbers. Conflicting credential transcripts can trigger a retry.
- B has no public developer kit; the Ray-Ban Meta tap and camera access is experimental and not publishable.

## Run it

Mac evals (needs `llama-server` with the Gemma 4 E2B GGUF on port 8092):

```bash
scripts/run-evals.sh --no-real                           # 49 suites, simulated cloud
swift test                                               # guard, memory and conversation timing
./scripts/context-demo.sh --step Mira Tara Pune Kochi     # disk-backed graph across restarts
./scripts/judge-check.sh                                 # synthetic action challenges
python3 scripts/check-consent/run.py                      # consent and local answer checks
python3 scripts/verify_phone.py /path/to/onevoice-log.jsonl --verification
swift run onevoice-eval evals/privacy.json --mock-cloud   # no network
```

iPhone: copy `app/Config/Local.example.xcconfig` → `Local.xcconfig` and `Secrets.example.xcconfig` → `Secrets.xcconfig`, then `cd app && LLAMA_XCFRAMEWORK=/path/to/llama.xcframework xcodegen generate && open OneVoice.xcodeproj`. Copy `gemma4-e2b.gguf` into the app's Documents. Whisper fallback: `docs/whisper-setup.md`. Relay: `relay/README.md`.

## Docs

| File | What's in it |
|---|---|
| [`docs/REQUIREMENTS.md`](docs/REQUIREMENTS.md) | The brief line by line: what "done" means for each test, and where we stand |
| [`docs/PM-SPEC.md`](docs/PM-SPEC.md) | Customer, agent spec as built, gate G1–G9, unit economics, roadmap |
| [`docs/ONLINE-OFFLINE.md`](docs/ONLINE-OFFLINE.md) | What runs where, online vs offline, with worked examples |
| [`docs/DECISIONS.md`](docs/DECISIONS.md) | What we built, cut and why |
| [`docs/TECH-SELECTION.md`](docs/TECH-SELECTION.md) | Why each model and tool, with the evidence |
| [`docs/EVALS.md`](docs/EVALS.md) | Eval design, results, speed, the ship / no-ship call |
| [`docs/FAILURE-CASES.md`](docs/FAILURE-CASES.md) | Failure cases and the fix for each |
| [`docs/RED-TEAM.md`](docs/RED-TEAM.md) | Worst failures, defences, what we fixed |
| [`docs/BEDROCK-AND-DEMO.md`](docs/BEDROCK-AND-DEMO.md) | Bedrock choice and prices, the demo script, hard questions |
| [`docs/EVIDENCE.md`](docs/EVIDENCE.md) | Conversations with people at the event, no names |
| [`docs/whisper-setup.md`](docs/whisper-setup.md) | Putting the Whisper fallback on the phone |
| [`evals/SCOREBOARD.md`](evals/SCOREBOARD.md) | Latest results per suite |
| [`relay/README.md`](relay/README.md) | The AWS relay: API, guard, deploy |

Built at the event on 19 Dec 2026. Prepared before, as the rules allow: the model files, compiled open-source libraries, and measurements of the phone's limits and candidate models.
