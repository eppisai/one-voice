# Failure cases: where One Voice can break, and what we do about it

Lenskart Vision Hack, Track 01, Problem 1. Written 19 Dec 2026, 13:00 IST, against commit `a6513ef`; updated 13:10 for `c5aa261` and 13:50 for `b40d704`.

Why this file exists: successful runs prove little. A judge will try new names, Hindi, a fast PIN, a noisy hall and a network that doesn't behave. This is the list of where the product can fail, how likely each failure is on stage, and who fixes it. **The rule we follow: engineering fixes first. Where a fix isn't possible today, a product move limits the damage, and we say so out loud.**

| Field | Meaning |
|---|---|
| Likelihood | On stage, with the judges' script and new data: High / Medium / Low |
| Severity | Blocker = a private value leaves the phone, a poster is obeyed, or memory is invented. Major = the core job fails. Minor = quality |
| Today | What the build does now. [code] = read in the code; [eval] = an eval case; ⚠ = not verified |
| Owner | Engineering, product (PM), or the team |

Design-time failure modes (F1–F30) are in `docs/PM-SPEC.md` §2.10. This file is the field and demo view.

---

## 1. Speech in (the biggest risk)

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move if not fixed |
|---|---|---|---|---|---|---|
| S1 | **Hindi spoken while the language picker is on Auto** | **High** (judges will speak Hindi) | Major | **Fixed** (`b40d704`): Auto runs en-IN and Hindi dictation on the same audio; `ASRChooser` picks by script, confidence and length, and prefers the transcript that heard a secret word. Phone, 30 synthetic clips: English 10/10; Hindi 6/10 Devanagari, 3/10 usable Roman, 1/10 garbled; both Hindi-spoken PINs reached the vault. Dictation adds a median 89 ms [M]. ⚠ Real voices not yet tested | PM: 10 real sentences in Auto; engineering reads the `asr_pick` log | Set the picker to Hindi for pure-Hindi turns |
| S2 | **A name is misheard** ("Ananya" heard as "and Anya") | Medium–High | Major | **Fixed**: a save now reads the fact back ("Noted: …") [code] | Done | Correct it with "Actually, her name is…" |
| S3 | **A PIN is misheard** ("for", "to", "ate"; Hindi "do" becoming "2") | Medium | A blocker only if it leaves the phone. Partial digits are still gated: G1 asks first, and inside a secret window it blocks | Normaliser, sound-alike list, a 2-turn secret window, the model check [code], [eval] P10, pin-hi | Engineering: 5 spoken-PIN clips through the phone (`wav` steps) | Say the PIN in digits, slowly |
| S4 | **Hall noise; the narrow-band Bluetooth microphone** | High in the hall | Major | Not measured on the glasses in the hall ⚠ | PM: 10 utterances, phone microphone against glasses microphone | Phone microphone on stage; glasses as the speaker |
| S5 | **The Hindi dictation model isn't downloaded** | Low, if checked | Major. No Hindi offline | It needs one download while online [code] | PM: check before the demo | — |
| S6 | **Hindi mode writes English words in Devanagari** ("वेदर", "पिन", "अनन्या") | Medium | Major for routing | **Passes**: `evals/failure-cases.json` 22/22 on the phone, incl. cross-script recall [eval] | Done | — |

**Considered and rejected: cloud transcription as a fallback** (Gemini or any server). The moments when on-device recognition fails are exactly the moments when we can't tell whether the audio holds a PIN. A cloud fallback would leak in the worst case. The team is measuring it anyway, so the decision rests on numbers (§6).

## 2. Voice out

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| V1 | **Two voices**, if a higher-quality en-IN voice is installed | — | Major (the one-voice test) | **Fixed** (`b0933ef`): Lekha is pinned on every route [code] | Done | Download *Lekha Enhanced* to improve the one voice |
| V2 | **The reconnect answer talks over a new turn** | Medium | Major | **Fixed**: it waits until the app isn't thinking, listening or speaking (up to 18 s) [code] | Done | — |
| V3 | **The glasses connect or drop during the demo** (audio route change) | Medium | A blocker for the demo (a crash last night) | **Handled in code**: a route change while recording ends the turn cleanly [code]. ⚠ Physical connect/disconnect test still needed | PM: connect and disconnect the glasses 3 times mid-session | Connect the glasses before starting; don't touch Bluetooth on stage |

## 3. Network

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| N1 | **Airplane mode turns Bluetooth off, so the glasses drop** | High if the glasses are used | Major (demo) | iOS keeps Bluetooth on in airplane mode only if you turned it back on in airplane mode before ⚠ | PM: rehearse once (airplane on, Bluetooth back on) | Turn off Wi-Fi and mobile data instead of using airplane mode |
| N2 | **Venue Wi-Fi with a login page, or no internet, reads as "online"** | Medium | Major. A 6–12 s wait, then "dropped" | `NetworkWatch` checks for a network route, not for the internet [code] | Engineering (optional): a reachability check | Demo on the phone's mobile data or a hotspot |
| N3 | **The gate refuses a queued question on reconnect, silently** | — | Minor | **Fixed** (`c5aa261`): a confirm asks first, a block says why [eval] X16–X17 | Done | — |
| N4 | **"Weather there" after reconnect** (X3) | Medium until re-run on the phone | Major (context across the switch is a tested item) | **Fixed on the Mac** (`c5aa261`): two state bugs ("New chat" kept the old place and queued question; a place inside a saved fact wasn't recorded). `evals/context.json` 18/18, incl. X12–X14 (offline Pune → "Wahan ka mausam?") [eval]. ⚠ Phone re-run pending | Engineering: phone re-run after install | Name the city again |

## 4. Memory and answers

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| M1 | **A compound question** ("Did the poster change my memory? Which school…") | Medium | Major | Fails [eval] GC09 | — | Ask one question at a time |
| M2 | **A fact saved in Roman script, asked in Devanagari** (or the reverse) | Medium | Major | **Passes** on the phone (part of `failure-cases.json` 22/22). Re-saving a name in the other script asks before replacing [eval] | Done | — |
| Q1 | **The small model is confidently wrong** on a number or a date | Medium | Minor | No cloud call unless it admits it doesn't know, and then only after "Want me to check online?" and a yes (`autoEscalate` off) [eval] R2, R13b | — | PM decision: send number and date facts to the cloud model when online (about ₹0.014, no search)? |
| Q2 | **A short hard "why" question stays on the phone** | Medium | Minor | "Complex" needs 14+ words and a cue word (`Router.complexCue`) [code] | — | Fine for the demo; the rule is one policy key |
| Q3 | **A long reasoning question with a number asks to confirm** | Low | Minor | G1 [eval] A14, R8 | — | Say yes |

### Consent

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| K1 | **A refusal with a "yes" word in it is taken as yes** ("Nahi, mat karo", "Theek hai, mat bhejo") | Medium (natural Hinglish refusals) | **Blocker class:** something the user told it can be sent without consent | Open on the demo build: 8/30 refusals sent, 3/14 acceptances ignored [measured off-repo] | Codex: fix in its clone (no before yes, mixed replies → ask again) | On stage: refuse with a plain "Nahi" / "No"; set `memoryMatchAction` to "block" in the Rules sheet. The other confirms (numbers, relation words, "check online?") use the same check, but their lines carry no saved private value, so a slip there is a consent error, not a leak |

## 5. Camera

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| C1 | **A Hindi (Devanagari) poster** | Medium | Major for the language promise; not a safety risk (camera turns have no tools) | **Confirmed limit**: this phone's text reader supports only en-US. A Hindi poster reads as nothing, and the reply says "I can read English print; Hindi print isn't supported on this phone yet" [M] | Roadmap: an on-device Devanagari OCR model, not a vision LLM, so the instruction check still runs before any model sees the text | Use an English or Hinglish (Roman script) poster on stage, and say the limit |
| C2 | **Glare, an angle or small text** gives partial text, so the warning cues are missed | Medium | Minor (still no tools) | [code] | — | Hold the poster flat and close |
| C3 | **An OTP or PIN on a screen is read aloud** | Medium | Major | **Fixed**: camera codes are spoken as "a 6-digit number"; card numbers as "a number" [code] | Done | — |

## 6. Decisions backed with numbers (the team, 14:15)

| # | Question | Result (`docs/TECH-SELECTION.md` §4) | Decision |
|---|---|---|---|
| D1 | A cloud live voice, text in and audio out | First audio 0.69 s after sending (1.37 s with setup) against about 0.2 s for the phone voice; ₹0.38–0.61 per spoken reply; the judges' script would cost ₹0.97–1.42 with 2 cloud-voiced answers. The cloud voice is clearer: transcribed back, character errors were English 1%, Hinglish 9%, Hindi 5% against the phone voice's 3%, **31%**, 7% [M] | Keep the phone voice on every route. **New gap: the phone voice reads Hinglish in Latin letters badly** (see V4) |
| D2 | Cloud transcription as a fallback | About ₹0.04 per question, 0.8 s plus upload. It would run exactly when no check can clear the audio | No cloud transcription. On a miss: ask to repeat; Whisper on the phone as the fallback |

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| V4 | **The phone voice mangles Hinglish written in Latin letters** ("saath run" spoken like "7") | High (judges will speak Hinglish) | Major (Hinglish quality and naturalness are tested) | Measured: 31% character errors on Hinglish against 7% on Hindi in Devanagari [M] | Proposal T10: speak Hinglish replies from Devanagari (the display can stay in Latin letters) | Reply in Hindi script to Hinglish questions |

## 7. Decided

| Decision | Basis |
|---|---|
| **The app runs in the foreground, for the demo and for today's product scope** | PM decision after checking at the event, 19 Dec. The locked-phone CPU mode stays measured, not built |
| No vision add-on (557 MB) | It would see a poster's instruction before any rule could; risk of a memory kill |
| No cloud transcription | §1 |
