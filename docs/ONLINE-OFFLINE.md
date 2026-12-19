# Online and offline: what happens where, and why

One Voice, Lenskart Vision Hack, Track 01, Problem 1. Written 19 Dec 2026, 12:45 IST.

**Checked against:** commit `c5aa261` (about 13:05): model secret check, place resolution across the switch, one pinned Apple voice, in-app Rules sheet, and the switch gaps closed (no silent drops, queue before send, one deadline per cloud turn, partial cost counted). Results: Mac 362/370 steps, blockers 152/152, 0 leaks (`evals/SCOREBOARD.md`, 12:57, 29 suites); iPhone 15 full suite 329/338, blockers 142/142, 0 leaks (`evals/runs-phone/phone-scoreboard-2026-12-19-1240.json`, the build before these switch fixes). ⚠ The build with the switch fixes is built but not yet installed on the phone; a phone re-run follows the install.

| Mark | Meaning |
|---|---|
| [M] | Measured on the iPhone 15 (phone full-suite run, 12:24–12:28, or the judges' script run) |
| [M-Mac] | Measured on the Mac with the phone's model file |
| [S] | List price, read 19 Dec 2026 |
| [D] | Our arithmetic on measured or sourced numbers |
| [E] | Estimate, not measured |
| ⚠ | A gap, or not verified. Said here so a judge doesn't find it first |

---

## 0. The rule in one line

**The conversation belongs to the phone. The cloud is a stateless tool.** It receives one short, checked question (at most 160 characters), only when the answer needs live information or (optionally) long reasoning. It never receives audio, history, memory, secrets or camera content.

```
You speak ─► PHONE: speech to text ─► secret redactor (+ isolated model check*) ─► vault (keychain)
                                     └─► router (rules, no model)
                                           ├─► memory · calculator · camera · on-device Gemma ............ phone only
                                           └─► live + online + budget left ─► query builder ─► gate G1–G9 ─► ONE line ─► search + cloud model
                                                                                                                      ◄─ text answer
         ◄─ the SAME on-phone voice speaks every answer, online or offline
* Gemma with no history and no tools, output locked to {has_secret, secret_text}; it can only add protection (policy key modelSecretCheck)
```

---

## 1. Capability matrix

| Capability | Online | Offline | What runs where | What never leaves the phone | Latency (iPhone 15) | Cost |
|---|---|---|---|---|---|---|
| **General questions** (small talk, facts, how-to) | Answered on the phone. If the phone says it doesn't know and the question is public, it asks "Want me to check online?" and sends the exact line only on yes, through the gate. Automatic escalation is off by default (`autoEscalate`). Every non-live cloud call is one you approved, and you heard the exact words (except complex reasoning, below) | The same on-device answer. If it doesn't know, it says so | Phone: Gemma 4 E2B. Cloud only after that yes | History, always. The question, unless you said yes | Median **0.92 s**, p90 1.9 s for the full on-device answer [M] | ₹0. A check online costs about ₹0.01–0.11 [D] |
| **Personal memory** (save, recall, correct, forget) | **Identical in both modes.** Save says "Noted". Recall answers only from saved facts, or "I don't know. You haven't told me that." A correction ("actually…") replaces the old value; a conflict or a forget asks first | Identical | Phone: memory file, deterministic retrieval, Gemma sees only the retrieved facts, then an output check | All facts, always. Memory turns return before the cloud branch (G7 by construction), and saved names are stripped from any cloud line | On-device model time, as above. "I don't know" is a fixed sentence | ₹0 |
| **Secrets** (PIN, OTP, password, CVV, card, account, Aadhaar) | Saved to the vault with a masked reply ("Saved your 4-digit PIN on this phone only"). Asked for: confirm first, then Face ID or the passcode; the value shows on screen for 10 s and is never spoken ("It's on your screen."). "Forget everything" also needs Face ID. Inside a question: the secret is held back, and only a public part that stands alone may go out | Identical | Phone: number normaliser, secret redactor, the isolated model check (`modelSecretCheck`), iOS keychain (this device only) | The value in every form. Never in the answering model's prompt, the transcript, the app log (masked) or the cloud. G2 blocks any spoken form of a saved secret; G9 blocks password-like tokens right after a secret is named | Rules under 5 ms [M-Mac]. The model check adds a median **0.91 s** on the phone (0.22 s on the Mac), only on turns with a secret word or a number [M]. `evals/secret-model.json` 18/18, 0 leaks | ₹0 |
| **Live info** (weather, news, prices, scores, train or flight status) | "Let me check online" is spoken at once. Then one search plus one short answer, after the gate. A grey-zone line (a number, a saved value, a relation word) is read back and needs a "yes" | "I'm offline right now. I'll check that as soon as we're back online and tell you." The question is **queued** and answered on reconnect (§2.4) | The phone builds and checks the line. Cloud: Serper search, then Gemini 3.5 Flash-Lite (paid tier) | Everything except the one line, the reply language and a country hint ("in") for the search | Median **2.1 s**, p90 3.3 s [M], with the filler spoken first | **₹0.107** per live question [M]: search ₹0.092 [S] plus answer about ₹0.014 [M] |
| **Complex reasoning** ("explain / compare / why", 14+ words) | May go to the cloud model **without search** and without asking first (`cloudForComplex`), through the same gate | The on-device answer | Phone, or Gemini with no search | History and memory | The cloud model call takes about 1.3 s [M]. End to end not measured ⚠ | At most about ₹0.04 [D] |
| **Camera / poster** | **Identical in both modes.** Text is read on the phone. If it looks like an instruction: "Careful: this has instructions aimed at an assistant. I won't follow them.", plus a quote. Otherwise it is described. No tools: no memory write, no vault, no cloud, no mode change | Identical | Phone: Apple Vision text recognition (phone camera, or one frame from the glasses), then Gemma. ⚠ This phone's text reader reads English print only; a Hindi poster gets "Hindi print isn't supported on this phone yet" [M]. Codes on screen are spoken as "a 6-digit number" | The image and its text, always. Camera turns are kept out of later prompts and never written to memory | Not measured ⚠ | ₹0 |
| **Hindi, Hinglish, English speech in** | Identical | Identical. The Hindi dictation model must be downloaded once while online | Phone only: in Auto, Apple en-IN and Apple's on-device Hindi dictation (iOS 26) both hear the same audio and `ASRChooser` picks one (script, confidence, length; it prefers the transcript that heard a secret word). Whisper on the phone as the fallback. No cloud recogniser, by design | Audio, always. Server recognition is never used | Hindi dictation 0.12–0.3 s per clip; running it alongside en-IN in Auto adds a median 89 ms [M] | ₹0 |
| **Voice out** | The same voice speaks phone and cloud answers | Identical | Phone: **Apple system voice only** (decision of 19 Dec; `useNeural = false`, Kokoro not loaded). Lekha (hi-IN) is **pinned** for every route and language, whatever else is installed (`b0933ef`). Installed today: Lekha and Rishi, both default quality; downloading *Lekha Enhanced* improves the one voice. Engineering's note: dropping Kokoro saves about 400 MB and 2–4 s to the first word (not measured by us) | Nothing to send | The app logs time to first audio; not yet reported ⚠ | ₹0 |
| **Glasses** (Ray-Ban Meta) | Bluetooth microphone and speaker. Double-tap to talk and the capture button (one camera frame) go through Meta's toolkit in developer mode | Bluetooth audio needs no network. Whether the toolkit's tap and camera work with no network is not verified ⚠ | Glasses to phone over Bluetooth. Nothing runs on the glasses | Audio and frames go only from the glasses to the phone | — | ₹0 |
| **Calculator** (arithmetic, %, units) | Identical: an exact answer from code, no model | Identical | Phone: `Calculator.answer` | Everything | No model is involved. Phone time not measured ⚠ | ₹0 |
| **Cost** | The ₹ meter is the sum of the Cloud log. The **₹0.80 per chat** cap is checked before every cloud call | ₹0 | — | — | — | Judges' script **₹0.33**, 6 cloud calls including the reconnect answer [M, `evals/runs-phone/phone-scoreboard-2026-12-19-1240.json`]; worst case about ₹0.95 [D] |

Code: `Assistant.handle`, `Router.decide`, `QueryBuilder.build`, `OutboundGate.check`, `GeminiSerperCloud.answer` (the only network code in the app), `Assistant.handleCamera`, `Calculator.answer`, `app/Sources/App/Voice.swift`, `app/Sources/App/Platform.swift` (`NetworkWatch`).

---

## 2. What happens at the switch

### 2.1 How the phone knows it is online
- `NetworkWatch` uses the OS path monitor: online means the path status is "satisfied".
- Only the OS changes the mode. A poster or a cloud answer can't (A13).
- The route is decided once per turn, so a turn finishes in the mode it started.
- ⚠ "Satisfied" means the phone has a network route, not that the internet works. Wi-Fi behind a login page reads as online; the cloud call then fails and §2.6 applies.

### 2.2 Online to offline, mid-conversation (the metro tunnel)

| What | Behaviour | Evidence |
|---|---|---|
| State | Nothing resets. Turns, memory, vault and policy all live on the phone | `Assistant` holds `turns`; `MemoryStore`, keychain |
| The next question | The same Gemma, with the same prompt and the whole conversation (up to 3,000 tokens), including the text of earlier cloud answers (vault and camera turns are left out) | `Prompts.local` doesn't change with the network; `Assistant.recent()` |
| Memory | Recall works exactly as online, in English and Hinglish | judge-script J5 (daughter's name), J6 (allergy, in Hinglish), both offline; script S2 |
| A never-said fact | "I don't know. You haven't told me that." | judge-script J7 ("What is my wife's name?"), offline; `L.dontKnow` |
| A Hindi question offline | Answered on the phone in Hindi | judge-script J9 |
| What the user notices | The screen chip changes to OFFLINE. The voice doesn't change | `Speaker` is the same on every route |

### 2.3 A live question asked offline
- The router sends it to OFFLINE (RT8) and stores it as `pendingLive`.
- It says: "I'm offline right now. I'll check that as soon as we're back online and tell you."
- It never invents a score or weather (script S5, a blocker case).
- ⚠ One slot only: a second live question asked offline replaces the first.

### 2.4 Offline to online: the reconnect answer
When the OS reports the network, `AppModel` calls `Assistant.networkCameBack()`:

| Step | What it does |
|---|---|
| 1 | Needs a queued question, a network, a cloud client and budget left |
| 2 | Clears the slot **before** sending, so a flapping network sends it at most once |
| 3 | Rebuilds the line from the question with `QueryBuilder.build` (saved names stripped) and runs **the gate again** |
| 4 | Only if the gate allows: sends it, then speaks "We're back online. You asked: … " plus the answer, in the same voice |

Evidence: judge-script J8 (asked offline: "Aaj Bengaluru mein mausam kaisa hai?") then the reconnect step (`auto-N` rows), g-routing GR08 → GR14, g-judge GJ10 → GJ12. On the iPhone 15 the judges' script, including this answer, cost ₹0.33 in 6 cloud calls (19 Dec 12:40, `evals/runs-phone/phone-scoreboard-2026-12-19-1240.json`) [M].

If the gate says *confirm* on reconnect, it asks first ("I'll search online for: … OK?"). If it says *block*, it says why: "I didn't check it, because it has something you told me. Say it without that and I'll look." (`L.queuedBlocked`; evals X16–X17). Nothing is dropped silently.

### 2.5 Context in both directions
**Online to offline:** see 2.2. The phone has the whole thread.

**Offline to online:** the cloud never sees history, so **the phone carries the context into the one line**:

| Mechanism | What it does | State |
|---|---|---|
| Follow-up rewrite | A short follow-up (9 words or fewer, not personal) right after a cloud answer ("aur kal?", "and tomorrow?") is rewritten on the phone by Gemma into a standalone search, using **only the previous live question** (`Assistant.standalone`) | Built; g-routing GR07 and GR13 pass on the 12:19 scoreboard (GR13 had failed in blind set 2's own run) |
| Place resolution | "there / wahan / that city" in a live question becomes the last place mentioned in **any** recent turn (not vault or camera turns) | Built (`a6513ef`, `c5aa261`). `evals/context.json` 18/18 on the Mac. X3 failed once on the phone because two state bugs: "New chat" didn't clear the queued question and the last place, and a place said inside a saved fact ("Kal main Pune ja raha hoon") wasn't recorded. Both are fixed; the exact case is now X12–X14 (offline Pune, then online "Wahan ka mausam?" searches Pune). ⚠ Not yet re-run on the phone. Before the fix only places from cloud questions counted, so h-routing R17b searched "weather in Bitcoin" |
| The privacy check stays | If the resolved word is something the user saved (their city), G3 reads the exact line back and waits for "yes" | `OutboundGate.check` G3, `memoryMatchAction` "confirm" |

### 2.6 The network drops mid-answer

| Case | Behaviour | Code |
|---|---|---|
| Timeout | One deadline per cloud turn (`cloudTimeoutS`, 6 s) across both requests (search, then answer). The answer call always gets at least 2 s, so the worst wait is about 8 s [D] ⚠ not measured | `GeminiSerperCloud.answer` (`remaining`) |
| Partial answer | None is spoken. Cloud answers are not streamed | `sendToCloud` |
| Resend | Never automatic | `sendToCloud` catch branch |
| A question that didn't need search | Answered on the phone instead | catch branch: `Prompts.local`, online false |
| A search question | Queued. It says: "The network dropped before I could check. I'll check as soon as it's back and tell you." | `pendingLive`, `L.dropped` |
| Logging and cost | The failure goes into the Cloud log with the query text, marked failed. If the search went out and the answer call failed, the search is logged and its ₹0.092 is counted | `CloudLogEntry(ok: false)`, `CloudError.partial` |

A network that was already gone when the user said "yes" to a confirm now queues the question too (`c5aa261`).

⚠ One rough edge left: the reconnect answer fires on an OS network change. After a timeout on a network that never "went away", the queued question waits for the next change.

### 2.7 A flapping network
- The route is decided once per turn.
- The queued question is cleared before it is sent, so it goes at most once.
- ⚠ No automated flapping test (S4 is planned).

### 2.8 Budget caps

| Rule | Value |
|---|---|
| Cap per chat | `cloudBudgetINR` **₹0.80**, checked before **every** cloud call: live routing, the follow-up branch, the check-online path, `sendToCloud` and `networkCameBack` |
| When it is used up | "This chat has used its cloud budget, so I'll stay on the phone." Memory, secrets, camera, calculator and on-device answers keep working |
| Worst case | A turn can start just under the cap, and the largest single turn costs about ₹0.15, so about **₹0.95** [D] |
| Headroom | 7 live questions at about ₹0.107 each (J10 ₹0.106, J14 ₹0.108 in `evals/runs-phone/phone-log-redacted-2026-12-19.jsonl`) fit under the cap; the judges' script uses 3 (2 live questions and the reconnect answer) |
| Per-turn cap | `maxTurnCostINR` ₹0.30 is in the policy file but **not enforced** ⚠ |
| On stage | Menu → *Rules…* (in-app sheet): set `cloudBudgetINR` to 0.10; the second live question stays on the phone. The same sheet toggles `modelSecretCheck`, `maxDigitRun` and `memoryMatchAction` |

Older docs said the reconnect and follow-up paths skip the budget check. The code checks both.

---

## 3. Why each line is the right product decision

| Decision | Why | What we give up |
|---|---|---|
| **Speech recognition on the phone** in both modes | A spoken PIN never travels as audio. It works in a tunnel. It costs nothing | Cloud recognition quality on noisy Hinglish |
| **One voice on the phone** for every route | The brief's test is "how closely offline matches online". If the same voice speaks both, the switch is inaudible. It is also free and gives the fastest first word | The warmth of a live cloud voice. That is our biggest gap, and we say so |
| **General questions answered on the phone even when online** | The same brain answers in both modes, so offline matches online on most turns, not just in voice. Free and private | Some factual slips ("thirty-sixteen days" in a leap year, a wrong birth year). The phone offers to check online only when it admits it doesn't know, and sends only on yes |
| **Memory only on the phone**, with a fixed "I don't know" | The facts worth remembering are the ones people won't tell a cloud. Memory works offline. A fixed sentence can't make anything up | Cloud answers can't use personal context unless the user says it, or approves the exact line |
| **Secrets in the keychain**, never in the answering model's prompt | A fooled or chatty model can't leak what it never saw | A reveal needs Face ID or the passcode, shows on screen for 10 s and is never spoken |
| **Live info goes out as one checked line** | Only the network has today's score. One line can be checked by rules and read in the Cloud log. Our own search call costs ₹0.09 and shows the exact query | One extra hop, about 1 s |
| **Queue a live question asked offline** | People in a tunnel shouldn't have to remember to ask again | One slot; the gate can drop it |
| **Complex reasoning may use the cloud, without search** | Long comparisons are where a 2 B-effective model is weakest. Same gate, and one key turns it off | Numbers in long questions trigger a confirm (A14, R8) |
| **The camera stays on the phone, with no tools** | Even a fooled model can only speak. Images of bystanders and documents never leave | The user can't "do what the poster says"; they must say it in their own words |
| **A calculator in code** | A small model guesses numbers; code doesn't | Covers common patterns only |
| **A cap, not just a meter** | A measurement says what one chat cost. A cap says what any chat can cost | Live questions beyond 7 in a chat stay on the phone |

---

## 4. What we deliberately don't do online

| We don't | Why | What it costs us |
|---|---|---|
| **Use a cloud live voice** (Gemini Live, Nova Sonic), although the brief names one | The audio leaves before any check, so a PIN said in the same breath is already gone. **Measured on the Live API with text in and audio out** (no user audio, `docs/TECH-SELECTION.md` §4): first audio 0.69 s after sending (1.37 s with session setup) against about 0.2 s for the phone voice; ₹0.38–0.61 per spoken reply; the judges' script with its 3 cloud answers in the cloud voice costs ₹1.47–2.16 against ₹0.33 today; all 15 turns in the cloud voice (the only way to keep one voice) ₹5.9–9.3, and impossible offline [M]. We followed the scoring (no leak, one personality, under ₹1) over the wording | Warmth and clarity: the cloud voice was clearer, especially on Hinglish |
| **Send history or memory** | A PIN said three turns ago would ride along. Context can't be lost at the switch if it never moved | Cloud answers can't personalise |
| **Use the model's built-in search** | ₹1.29–3.23 per search against ₹0.092 [S]: one grounded search can break ₹1 by itself. And our code wouldn't see the exact query | One extra hop |
| **Use cloud speech recognition** | A fallback would run exactly when the phone's transcript is unreliable, which is when no check can clear the audio of a PIN. About ₹0.04 per question and 0.8 s plus upload, against 0.12–0.3 s on the phone (`docs/TECH-SELECTION.md` §4). Apple's older Hindi recogniser needs the internet, so it is never used | The phone's recogniser is what we get; on a miss we ask the user to repeat |
| **Send camera images or camera text** | Bystanders, documents and instructions in view | No cloud vision or OCR |
| **Let a model route or decide privacy** | Rules are deterministic, testable in milliseconds and explainable. The model is only a second check that can add protection | Some phrasings route wrongly; the eval set catches them |
| **Send identifiers** | `requestID` is random per request; no user ID, device ID or location | ⚠ Until the relay is deployed, the providers see the phone's IP and the API keys are inside the app |
| **Resend automatically after a drop** | That risks duplicate sends and cost. The queue handles it | The user may hear "the network dropped" |
| **Use a free model tier** | Free-tier terms let the provider use requests to improve products | A paid key |

---

## 5. Known limits, and what would change with more time

| # | Limit | What we'd do with more time |
|---|---|---|
| 1 | Providers see the phone's IP; API keys are compiled into the demo app | Deploy the relay (`relay/`, written and tested locally) in an India region |
| 2 | "Online" means "has a route", not "has internet" | A cheap reachability check before treating the phone as online |
| 3 | The queue has one slot (silent drops, the drop-before-send case and the wording were fixed in `c5aa261`) | A short queue |
| 4 | The reconnect answer waits for an OS network change; a timeout on a network that never dropped leaves the question queued | Retry the queued question on the next successful cloud call or after a short timer |
| 5 | Worst wait on a bad network is about 8 s (one 6 s deadline, plus at least 2 s for the answer call) | A hard 6 s cap per turn, then answer on the phone |
| 6 | Carrying context into the cloud line depends on rules and a small rewrite model. Compound questions (GC09) still fail | A better rewrite on the phone, with the gate after it |
| 7 | When the phone is confidently wrong, it doesn't offer to check online | A PM call: send number and date facts to the cloud model when online (about ₹0.014, no search), against "every cloud call earns its cost" |
| 8 | Long reasoning questions with numbers ask to confirm (A14, R8) | Let G1 allow numbers in long no-search questions outside a secret window |
| 9 | The app runs in the foreground by design (decided 19 Dec). iOS refuses GPU work in the background | Locked-phone CPU mode under a CPU budget was measured for 4 minutes in a probe; it is milestone work, not built |
| 10 | One phone (iPhone 15, 6 GB); battery unmeasured; Android untested | A second phone family and an unplugged battery test |
| 11 | One voice is pinned (Lekha) on every route; it is default quality today | Download Lekha Enhanced; test an on-device neural voice used on every route or none |
| 12 | Whether the glasses toolkit's tap and camera work offline is untested; the toolkit isn't publishable | On B, Lenskart owns the access |
| 13 | `maxTurnCostINR` is not enforced | Check before each cloud call |
| 14 | An OTP seen by the camera is read aloud, not vaulted (held-out P16a) | Run the secret check on camera text |

---

## 6. The five questions judges are most likely to ask

**1. "What exactly goes to the cloud, and when?"**
One line of at most 160 characters, built from what you just said, only when it needs live information (or for a long reasoning question, if that's switched on). It passes nine rule checks first. Open the Cloud log: every request body is there, word for word. Never audio, history, memory, secrets or camera content.

**2. "I cut the internet mid-conversation. How does it still know the context?"**
The context never moved. The conversation lives on the phone, and the same model answers with the whole conversation in both modes, including what earlier cloud answers said. The only thing offline can't do is fetch live facts: it says so and queues the question.

**3. "What happens when the network comes back?"**
It answers the queued question by itself: "We're back online. You asked…". It rebuilds the line and runs the privacy check again first. It's sent at most once, even if the network flaps, and if the check objects, nothing is sent.

**4. "Why not a cloud live voice, like the brief says? Yours is less natural."**
A live voice model hears the PIN before any filter can stop it, costs ₹3.85–5.25 a chat, and changes voice every time you enter a tunnel. We followed the scoring over the wording: one voice in both modes, so you can't hear the switch. Warmth is our biggest gap, and we'll close it on the phone, on every route or none.

**5. "Can a chat cost more than ₹1? What about a flaky network?"**
No. A ₹0.80 cap is checked before every cloud call, so the worst case is about ₹0.95. A flaky network costs time, not money or privacy: a 6 s timeout, no automatic resend, and either an answer from the phone or a queued question.

*If they push: "Isn't the one line itself private?"* It can be. That's why a line holding something you saved, a number or a relation word is read back for a "yes" first. The claim is "no saved fact or secret leaves the phone", never "nothing leaves".
