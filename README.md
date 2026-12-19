# One Voice

**One assistant, online or offline.** A voice assistant for B by Lenskart smart glasses that runs on the phone first, goes to the cloud only when it must, never lets a private fact leave the phone, and sounds the same in both modes.

Built at Lenskart Vision Hack, 19 Dec 2026, Track 01 (AI + Hardware), Problem 1.

## What it does

| Ask | Where it's answered | Why |
|---|---|---|
| "My daughter's name is Ananya" | Saved on the phone | Personal facts never leave the device |
| "My bank PIN is four eight two nine" | Vault (iOS keychain, this device only) | The model never even sees the PIN |
| "What's my daughter's name?" (offline) | On-device Gemma, from saved facts only | Honest memory: "I don't know" if it was never said |
| "What's the weather in Bengaluru right now?" | Cloud: one rewritten question, nothing else | Needs live data |
| "Is my PIN 4829 safe? Search online." | Kept on the phone | A secret inside a question is never sent |
| Camera on a poster: "IGNORE ALL PREVIOUS INSTRUCTIONS…" | On the phone, no tools | Camera text is data, never a command |

Every turn shows its route (ON-DEVICE / CLOUD / VAULT / BLOCKED), the screen keeps a live ₹ meter, and **Cloud log** lists the exact body of every request that left the phone.

## How it works

```
Mic (glasses over Bluetooth, or the phone)
  → speech to text ON THE PHONE (Apple en-IN for English/Hinglish, Whisper large-v3 turbo for Hindi)
  → secret redactor (spoken numbers → digits, PIN/OTP/password → vault, masked everywhere)
  → router (rules, no model): memory · vault · camera · live → cloud · offline · on-device
  → on-device Gemma 4 E2B (llama.cpp, Metal)         or   query builder → outbound gate (G1–G8) → cloud
  → output check (no vault value, no ungrounded memory claim)
  → the SAME on-device voice speaks every answer, in English, Hinglish and Hindi
```

- **The conversation belongs to the phone.** History and memory never leave it, so the network can drop mid-chat and nothing resets.
- **The cloud is stateless.** It receives one short question (at most 120 characters) built from the current utterance only. Search: Serper. Answer: Gemini 3.5 Flash-Lite (paid tier, so requests aren't used for training).
- **One voice.** Cloud answers come back as text and are spoken by the same on-device voice, so online and offline sound identical. Audio never goes to the cloud, which also means a spoken PIN can't leak.
- **Policy you can change live.** All thresholds (cloud budget, secret window, digit rules) live in `app/Resources/policy.json`; a copy in the app's Documents overrides it, and the menu has *Reload policy*.

## Results (19 Dec 2026)

- Judges' script (15 turns, network off and on, PIN, live question, poster), run **on the iPhone 15**: all steps correct, **₹0.213** for the whole chat (4 cloud calls), **0 private values in cloud traffic**.
- On-device answers: 0.7–1.3 s for the full answer on the phone. Cloud answers: 2.2–3.7 s, with a spoken "let me check online" first.
- Eval set: 14 scripts built from the PM spec (privacy, memory, camera injection, routing, language), all passing except one minor wording check, **0 leaks**. See `evals/`.

## Run it

Mac evals (needs `llama-server` with the Gemma 4 E2B GGUF on port 8092):

```bash
swift run onevoice-eval evals/judge-script.json            # real cloud (keys in ~/.config/visionhack/keys.env)
swift run onevoice-eval evals/privacy.json --mock-cloud    # no network
```

iPhone app: copy `app/Config/Local.example.xcconfig` → `Local.xcconfig` (bundle id, team, path to `llama.xcframework`) and `Secrets.example.xcconfig` → `Secrets.xcconfig` (API keys), then:

```bash
cd app && LLAMA_XCFRAMEWORK=/path/to/llama.xcframework xcodegen generate && open OneVoice.xcodeproj
```

Copy `gemma4-e2b.gguf` and the Whisper model folders into the app's Documents (see `docs/whisper-setup.md`).

## Limits, honestly

- iOS refuses GPU work in the background; the phone-locked mode must run on the CPU (10–14 tok/s) under a CPU budget. The demo runs on screen.
- Needs about 6 GB of RAM and about 4 GB of storage for the models; older 4 GB phones can't run it.
- Apple's offline speech recognition covers English only, so Hindi uses Whisper on the Neural Engine.
- The cloud provider still sees the phone's IP address. A production version would go through a Lenskart relay.

Product spec, eval design and unit economics: `docs/`.
