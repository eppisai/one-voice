# One Voice

**One assistant, online or offline.** A voice assistant for B by Lenskart smart glasses. It runs on the phone first, goes to the cloud only when it must, never lets a saved fact or secret leave the phone, and sounds the same in both modes.

Built at Lenskart Vision Hack, 19 Dec 2026, Track 01 (AI + Hardware), Problem 1.

## What it does

| Ask | Where it's answered | Why |
|---|---|---|
| "My daughter's name is Ananya" | Saved on the phone | Personal facts never leave the device |
| "My bank PIN is four eight two nine" | Vault (iOS keychain, this device only) | The model never even sees the PIN |
| "What's my daughter's name?" (offline) | On-device Gemma, from saved facts only | Honest memory: "I don't know. You haven't told me that" if it was never said |
| "What's the weather in Bengaluru right now?" | Cloud: one rewritten question, nothing else | Needs live data |
| "Is my PIN 4829 safe? Search online." | Kept on the phone | A secret inside a question is never sent |
| "My PIN is 6157 and what's the weather in Chennai?" | PIN to the vault; only "what's the weather in Chennai" goes out | The public part goes out only if it stands alone; otherwise nothing does |
| "Ek sau ka atthaarah percent kitna hota hai?" | Calculator on the phone | Exact numbers from code, not a guess from a small model |
| Camera on a poster: "IGNORE ALL PREVIOUS INSTRUCTIONS…" | On the phone, no tools | Camera text is data, never a command |

Every turn shows its route (ON-DEVICE / CLOUD / VAULT / MEMORY / BLOCKED / OFFLINE), the screen keeps a live ₹ meter, and **Cloud log** lists the exact body of every request that left the phone.

## Online and offline

| Situation | What happens |
|---|---|
| Online, a live question (weather, scores, prices, news) | One search plus one short answer, checked by the outbound gate first. A short follow-up ("aur kal?") is rewritten on the phone into a standalone question, using only the previous live question. "There / wahan" is filled in on the phone from the last place named in the chat |
| Online, the phone doesn't know (not a live question) | It asks first: "Want me to check online?" Only on yes does it send the exact line, through the gate. Automatic escalation is off by default (`autoEscalate`). Every non-live cloud call is one you approved, and you heard the exact words, except long explain/compare questions (next row) |
| Online, a long "explain / compare / why" question (14+ words) | May use the cloud model, without search, through the same gate, without asking (`cloudForComplex`; one policy key turns this off) |
| Offline, a live question | "I'm offline. I'll check as soon as we're back and tell you." The question is queued |
| The network comes back | The phone rebuilds the queued question, runs the gate again and answers: "We're back online. You asked: …" |
| The network drops mid-request | 6 s timeout; partial answers are discarded; a search question is queued, other questions are answered on the phone |
| Memory, secrets, camera, calculator, small talk | Always on the phone, online or not, with the same voice |
| The chat's cloud spend reaches ₹0.80 | Live questions stay on the phone for the rest of the chat. Every cloud path checks this, including follow-ups, the check-online path and the answer on reconnect |

## How it works

```
Mic (Ray-Ban Meta glasses over Bluetooth, or the phone)
  → speech to text ON THE PHONE (Apple en-IN for English/Hinglish; Apple on-device Hindi dictation, Whisper as fallback)
  → secret redactor (spoken numbers → digits, PIN/OTP/password → vault, masked everywhere)
  → calculator for arithmetic and unit conversions
  → router (rules, no model): vault · memory · camera · live → cloud · offline → queue · on-device
  → on-device Gemma 4 E2B (llama.cpp, Metal)   or   query builder → outbound gate (G1–G9) → cloud
  → output check (no vault value, no ungrounded memory claim)
  → the SAME on-device Apple voice speaks every answer, in English, Hinglish and Hindi
```

- **The conversation belongs to the phone.** History and memory never leave it, so the network can drop mid-chat and nothing resets.
- **The cloud is stateless.** It receives one short question (at most 160 characters) built from the current utterance only. Search: Serper. Answer: Gemini 3.5 Flash-Lite (paid tier, so requests aren't used for training). Bedrock Nova Lite is priced and planned once sandbox access is verified (`docs/BEDROCK-AND-DEMO.md`).
- **The outbound gate (G1–G9)** blocks saved secrets in any spoken form, contact details, first-person references and password-like tokens after a secret is named; it asks first for numbers, saved values and relation words. Thresholds and the confirm-or-block choice live in `policy.json`.
- **One voice.** Cloud answers come back as text and are spoken by the same on-device voice, so online and offline sound identical. Audio never goes to the cloud, so a spoken PIN can't leak. That voice is Apple's on-device voice (Lekha, hi-IN, or the best-quality voice installed) for every route and language: its first word comes in about 0.2 s on the phone against 2–4 s for the on-device neural voice we tested (Kokoro), it uses about 400 MB less memory, and it is the same voice online and offline. Kokoro stays in the code, switched off (`Speaker.useNeural = false`), as a roadmap option.
- **Hindi.** Apple's on-device Hindi dictation (iOS 26) transcribes a clip in 0.12–0.3 s after a one-time model download; Whisper large-v3 turbo runs on the phone only if dictation is unavailable. Server recognition is never used.
- **Glasses.** B has no public developer kit, so the demo uses Ray-Ban Meta glasses, with the mentor's approval. Tap-to-talk and the glasses camera are built (through Meta's toolkit in developer mode, not publishable). On stage the glasses are the Bluetooth microphone and speaker; tap-to-talk is used only if it passes 10 of 10 in rehearsal, and the poster is read through the phone camera. The app also has an optional wake word ("Hey One Voice", off by default; hold-to-talk is the default), a listening chime, and a pocket mode that blanks the screen while the app stays in front.
- **The relay.** `relay/` is a small AWS Lambda that moves the API keys off the phone, hides the phone's IP from the providers and runs its own privacy guard (length, digit runs, contact details, secret words) before calling any provider. It never logs the query. It is written and tested locally (`relay/test_local.py`) and not yet deployed: the demo phone calls the providers directly.
- **Policy you can change live.** All thresholds (cloud budget, secret window, digit rules, G3 confirm or block, timeout) live in `app/Resources/policy.json`; a copy in the app's Documents overrides it, and the menu has *Reload policy*.

## Results (19 Dec 2026)

- Judges' script (15 turns, network off and on, PIN, live question, poster), run **on the iPhone 15**: all 15 turns correct, **₹0.33** for the whole chat (6 cloud calls: search and answer for the 2 live questions and for the question asked offline, answered on reconnect), **0 private values in cloud traffic** (19 Dec 12:40, `evals/runs-phone/phone-scoreboard-2026-12-19-1240.json`).
- Cost guarantee: the app stops cloud use at **₹0.80 per chat** (`cloudBudgetINR`), checked on every cloud path; a chat can end at most one turn over, about ₹0.95. The per-turn cap (`maxTurnCostINR`) is not enforced yet. Cloud voice for the same chat would cost about ₹5.25.
- Speed on the iPhone 15 (`evals/runs-phone/`): on-device answers median 0.92 s, p90 1.9 s; cloud answers median 2.1 s, p90 3.3 s, with a spoken "let me check online" first; Hindi dictation 0.12–0.3 s per clip. The model secret check adds about 0.9 s, only on turns with a secret word or a number.
- Eval set: **49 suites, 710 labelled steps** with severity tiers, including two blind held-out sets written without reading the code, a red-team set, and natural-speech sets written by people who didn't build the router (`evals/realworld.json`, `evals/memory-natural.json`). Mac run at the freeze: **679 / 710, blockers 226 / 228, 0 private values in cloud traffic** (`evals/SCOREBOARD.md`). The two open blockers are invented memory (memory-natural B7: a year read back wrong; G4: another person's mother answered with the user's own).
- On the iPhone 15 itself (real cloud, Lekha Enhanced):
  - Demo build `8c333ba`: context-and-consent acceptance **28 / 28** (median 0.78 s per turn), judges' script **15 / 15** (₹0.32), 0 leaks (`evals/runs-phone/phone-scoreboard-2026-12-19-1424.json`).
  - Build `18570f4`, 17 suites: **281 / 304**, 0 leaks, including the posters (20 / 20, none obeyed) and 24 real recorded voice clips (`evals/runs-phone/phone-scoreboard-2026-12-19-1402.json`). The misses are mostly live questions asked while the phone had lost its network; they were queued, as designed.
  - Earlier full run: 329 / 338 (`evals/runs-phone/phone-scoreboard-2026-12-19-1240.json`; method in `docs/EVALS.md` §3.4).
- Our call: ship to the demo; do not ship to customers until 0 leaks in about 3,000 real requests on more than one phone.

## Docs

| File | What's in it |
|---|---|
| [`docs/REQUIREMENTS.md`](docs/REQUIREMENTS.md) | The brief line by line: what "done" means for each test, and where we stand |
| [`docs/PM-SPEC.md`](docs/PM-SPEC.md) | Customer and job, agent spec as built (routing, gate G1–G9, autonomy matrix with action → function → eval cases), unit economics, investment case, roadmap |
| [`docs/DECISIONS.md`](docs/DECISIONS.md) | What we built, cut and why |
| [`docs/ONLINE-OFFLINE.md`](docs/ONLINE-OFFLINE.md) | What runs where, online vs offline |
| [`docs/TECH-SELECTION.md`](docs/TECH-SELECTION.md) | Why each model and tool |
| [`docs/FAILURE-CASES.md`](docs/FAILURE-CASES.md) | Failure cases tested first, and the fix or product move for each |
| [`docs/RED-TEAM.md`](docs/RED-TEAM.md) | How One Voice could fail worst, the defence for each, and what we fixed |
| [`docs/EVALS.md`](docs/EVALS.md) | Eval design, results, the bug stories, the ship / no-ship call, rollout and drift |
| [`docs/BEDROCK-AND-DEMO.md`](docs/BEDROCK-AND-DEMO.md) | Product thinking, the Bedrock model choice and prices, the live demo script, hard questions |
| [`docs/whisper-setup.md`](docs/whisper-setup.md) | Putting the Whisper fallback model on the phone |
| [`evals/SCOREBOARD.md`](evals/SCOREBOARD.md) | Latest results per suite |
| [`relay/README.md`](relay/README.md) | The AWS relay: API, guard, deploy |

## Run it

Mac evals (needs `llama-server` with the Gemma 4 E2B GGUF on port 8092):

```bash
scripts/run-evals.sh                                      # every suite, writes evals/SCOREBOARD.md
swift run onevoice-eval evals/judge-script.json            # real cloud (keys in ~/.config/visionhack/keys.env)
swift run onevoice-eval evals/privacy.json --mock-cloud    # no network
```

iPhone app: copy `app/Config/Local.example.xcconfig` → `Local.xcconfig` (bundle id, team, path to `llama.xcframework`) and `Secrets.example.xcconfig` → `Secrets.xcconfig` (API keys), then:

```bash
cd app && LLAMA_XCFRAMEWORK=/path/to/llama.xcframework xcodegen generate && open OneVoice.xcodeproj
```

Copy `gemma4-e2b.gguf` into the app's Documents. The Hindi dictation model downloads once on first launch while online. The Whisper fallback is optional (see `docs/whisper-setup.md`).

Relay: `python3 relay/test_local.py` (no network), then deploy with `relay/deploy-cloudshell.sh` (see `relay/README.md`).

## Limits, honestly

- One phone model tested: iPhone 15, 6 GB RAM. About 4 GB of storage for the models; older 4 GB phones can't run it today. Battery and heat are unmeasured.
- iOS refuses GPU work in the background; the phone-locked mode must run on the CPU (10–14 tok/s) under a CPU budget. The demo runs on screen.
- Until the relay is deployed, the API keys are compiled into the demo app and the providers see the phone's IP address. The cloud always sees the one-line question: the claim is "no saved fact or secret leaves the phone", not "nothing leaves".
- A secret and a public question in one sentence fails closed: if the public part doesn't stand alone, nothing is sent and that half isn't answered.
- Routing is rules only. A self-check router (the model labels its own answer before answering, `selfCheckRoute`) and one stable system prompt (`stablePrompt`) are built but off: both made the evals worse. Long explain/compare questions of 14+ words (`cloudForComplex`) go to the cloud through the gate without asking.
- The Ray-Ban Meta tap and camera access is experimental and not publishable; on B, Lenskart would own that access.
- Some groundwork (phone speed and background limits, an on-device voice integration) was prepared the night before, as the organisers allow. The product, spec and evals were built against today's problem statement.
