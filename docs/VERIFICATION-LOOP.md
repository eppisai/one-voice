# Verification: per-turn guards, traces, and the failure-to-test loop

One Voice, Lenskart Vision Hack, 19 Dec 2026. Demo build on the iPhone 15: `8c333ba`. Repo head: `3c0898f` (adds two honest-memory fixes, Mac-verified only).

## 1. What checks every turn, on the phone (the step trace)

| Step | Checker | Kind | What it can do |
|---|---|---|---|
| 1 | Secret redactor + number normaliser | Fixed code | Moves a PIN, OTP or password to the keychain vault before any answering prompt is built |
| 2 | Isolated secret check (Gemma, no tools, no history, JSON-locked output) | **Independent guard model** | Can only *add* protection (vault a value the rules missed); never clears one |
| 3 | Router | Fixed code | Chooses vault, memory, camera, calculator, phone, or live; personal live questions are blocked |
| 4 | Outbound gate G1–G9, before any network call | **Hard policy engine** | Blocks secrets in any spoken form, contact details and first-person markers; asks first for saved values, numbers and relation words |
| 5 | Single network exit (`GeminiSerperCloud.answer`) | Fixed code | The only code that sends anything; every body is logged |
| 6 | Grounding check on memory answers | Fixed code | Replaces any name or number not in the saved facts with "I don't know" |
| 7 | Output mask, including streamed speech | Fixed code | No vault value is spoken, shown or logged |
| HITL | Face ID before revealing a secret or "forget everything"; a spoken read-back before sending anything the user told it | Exception-only human approval | About 2% of turns ask the user (eval confirm rate) |

**A live trace:** every turn on screen shows its route, the **reason** (including the gate rule, e.g. "gate G3: asked before sending"), the time and the ₹. The **Cloud log** (menu) lists every outgoing request: host, exact body, ₹ and ms, plus the chat's total. On the Mac, `swift run onevoice-eval <suite>` prints each step's route, ms, reply, the full cloud log and a leak scan.

## 2. The loop that ran today

Each finding below came from a checker that was not the code's author. Each became a permanent test.

| Found | By | Fix | Now a test in |
|---|---|---|---|
| Passwords made of letters (and letters plus digits) leaked | Blind held-out sets (written without reading the code) | `9e63074` | `heldout/h-privacy.json` P23b, P25; `pin-hi.json` |
| A PIN plus a public question dropped the public half | Blind set 2 (GJ13) | `76eb5ac` | `heldout2/g-judge.json` GJ13 |
| "Weather there" after reconnect lost the place | Phone run (X3) | `c5aa261` | `context.json` X12–X14 |
| Hindi in Auto mode garbled; PIN said in Devanagari number words | Failure-case review, real voice clips | `b40d704`, `18570f4` | `failure-cases.json`, `hinglish-numbers.json` |
| **9 private values reached the cloud** through automatic fallback; facts said with fillers not saved | Natural-speech red team (37 + 66 turns) | `18570f4`: automatic fallback off (asks first), session-private names, filler-aware and named-person fact saving (rules; a model-assisted capture check was not built) | `realworld.json`, `memory-natural.json` |
| "Same answer again": a long message saved and read back; a test word left in the vault | Phone use | `18570f4` | `regression-loop.json` |
| Venue network timeouts; a stale reconnect answer | Phone runs | `8c333ba` (9 s deadline, conversation id) | `phone-smoke.json`, phone scoreboards |
| Invented memory (1962 read back as 1960); "Noted" without saving | Independent side-by-side | `3c0898f` (Mac only; a known limit on the demo build) | `memory-natural.json` B7, `honesty.json` |
| One-model mode invented search answers for follow-ups | Independent side-by-side on every commit | Kept **off**; fixes in `3c0898f`, still below the bar | Side-by-side suites |

**Independent verification on every commit:** a separate session rebuilt each commit from a clean `git archive` and re-ran every suite (with the one-model switch on and off), plus a 28-step context-and-consent acceptance test owned by the product side. Nothing was installed on the phone without passing it.

**Results on the demo build:** on the phone, 0 private values in cloud traffic in every suite; acceptance 28/28; judges' script 15/15. On the Mac at `3c0898f`: 49 suites, 680/710 steps, 0 leaks.

## 3. After launch (designed, not running)

Shadow on staff phones, then a 1% canary, then general release, each with kill criteria (`docs/EVALS.md`). Telemetry is counts only (gate decisions by rule, confirm "no" rate, ₹ per chat). A "this was wrong" tap builds a redacted reproduction on the phone, which becomes a test once the user approves.
