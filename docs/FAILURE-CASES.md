# Failure cases: where One Voice can break, and what we do about it

Lenskart Vision Hack, Track 01, Problem 1. Written 19 Dec 2026, 13:00 IST, against commit `a6513ef`; updated 13:10 for `c5aa261`.

Why this file exists: successful runs prove little. A judge will try new names, Hindi, a fast PIN, a noisy hall and a network that doesn't behave. This is the list of where the product can fail, how likely each failure is on stage, and who fixes it. **The rule we follow: engineering fixes first. Where a fix isn't possible today, a product move limits the damage, and we say so out loud.**

| Field | Meaning |
|---|---|
| Likelihood | On stage, with the judges' script and new data: High / Medium / Low |
| Severity | Blocker = a private value leaves the phone, a poster is obeyed, or memory is invented. Major = the core job fails. Minor = quality |
| Today | What the build does now. [code] = read in the code; [eval] = an eval case; ⚠ = not verified |
| Owner | Eng = engineering session; Tech = tech-selection session; PM = Aman |

Design-time failure modes (F1–F30) are in `docs/PM-SPEC.md` §2.10. This file is the field and demo view.

---

## 1. Speech in (the biggest risk)

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move if not fixed |
|---|---|---|---|---|---|---|
| S1 | **Hindi spoken while the language picker is on Auto** | **High** (judges will speak Hindi) | Major. A wrong transcript means a wrong route and a wrong answer | In Auto, only Apple's en-IN recogniser runs. Hindi dictation runs only if the picker is set to Hindi, or if en-IN returns nothing (`AppModel.releaseMic`) [code]. Pure Hindi through en-IN comes out as garbled Roman text | Eng: in Auto, also run Hindi dictation on the same audio (0.12–0.3 s [M]) and pick by script and confidence. Test 10 Hindi, 10 Hinglish and 10 English clips on the phone | Set the picker to Hindi for Hindi turns, and say "language is chosen per conversation today" |
| S2 | **A name is misheard** ("Ananya" heard as "and Anya") | Medium–High | Major. A wrong fact is saved, and recall fails later | "Noted" is spoken; the transcript is shown [code] | Eng: read the saved fact back ("Noted: your daughter is Ananya") | Watch the screen; correct it with "Actually, her name is…" (supersede works [eval] M5) |
| S3 | **A PIN is misheard** ("for", "to", "ate"; Hindi "do" becoming "2") | Medium | A blocker only if it leaves the phone. Partial digits are still gated: G1 asks first, and inside a secret window it blocks | Normaliser, sound-alike list, a 2-turn secret window, the model check [code], [eval] P10, pin-hi | Eng: 5 spoken-PIN clips through the phone (`wav` steps) | Say the PIN in digits, slowly |
| S4 | **Hall noise; the narrow-band Bluetooth microphone** | High in the hall | Major | Not measured on the glasses in the hall ⚠ | PM: 10 utterances, phone microphone against glasses microphone | Phone microphone on stage; glasses as the speaker |
| S5 | **The Hindi dictation model isn't downloaded** | Low, if checked | Major. No Hindi offline | It needs one download while online [code] | PM: check before the demo | — |
| S6 | **Hindi mode writes English words in Devanagari** ("वेदर", "पिन", "अनन्या") | Medium | Major for routing. A blocker if a Devanagari secret word is missed | Some Devanagari forms are in the router and redactor lists [code] | Eng: 10 Hindi-mode sentences with English words in them through the suite | Use the English picker for English-heavy turns |

**Considered and rejected: cloud transcription as a fallback** (Gemini or any server). The moments when on-device recognition fails are exactly the moments when we can't tell whether the audio holds a PIN. A cloud fallback would leak in the worst case. Tech is measuring it anyway, so the decision rests on numbers (§6).

## 2. Voice out

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| V1 | **Two voices**, if a higher-quality en-IN voice is installed | — | Major (the one-voice test) | **Fixed** (`b0933ef`): Lekha is pinned on every route [code] | Done | Download *Lekha Enhanced* to improve the one voice |
| V2 | **The reconnect answer talks over a new turn** | Medium | Major. Two answers at once | `net.onChange` calls `networkCameBack` with no check that a turn is running [code] | Eng: hold the reconnect answer until the current turn finishes | Wait a beat after the network returns |
| V3 | **The glasses connect or drop during the demo** (audio route change) | Medium | A blocker for the demo (a crash last night) | The microphone tap uses `format: nil` [code]. Rebuilding the engine on a route change is not verified ⚠ | Eng: connect and disconnect 3 times mid-session on the phone | Connect the glasses before starting; don't touch Bluetooth on stage |

## 3. Network

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| N1 | **Airplane mode turns Bluetooth off, so the glasses drop** | High if the glasses are used | Major (demo) | iOS keeps Bluetooth on in airplane mode only if you turned it back on in airplane mode before ⚠ | PM: rehearse once (airplane on, Bluetooth back on) | Turn off Wi-Fi and mobile data instead of using airplane mode |
| N2 | **Venue Wi-Fi with a login page, or no internet, reads as "online"** | Medium | Major. A 6–12 s wait, then "dropped" | `NetworkWatch` checks for a network route, not for the internet [code] | Eng (optional): a reachability check | Demo on the phone's mobile data or a hotspot |
| N3 | **The gate refuses a queued question on reconnect, silently** | — | Minor | **Fixed** (`c5aa261`): a confirm asks first, a block says why [eval] X16–X17 | Done | — |
| N4 | **"Weather there" after reconnect** (X3) | Medium until re-run on the phone | Major (context across the switch is a tested item) | **Fixed on the Mac** (`c5aa261`): two state bugs ("New chat" kept the old place and queued question; a place inside a saved fact wasn't recorded). `evals/context.json` 18/18, incl. X12–X14 (offline Pune → "Wahan ka mausam?") [eval]. ⚠ Phone re-run pending | Eng: phone re-run after install | Name the city again |

## 4. Memory and answers

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| M1 | **A compound question** ("Did the poster change my memory? Which school…") | Medium | Major | Fails [eval] GC09 | — | Ask one question at a time |
| M2 | **A fact saved in Roman script, asked in Devanagari** (or the reverse) | Medium | Major | A cross-script fallback exists [code] ⚠ not phone-tested | Eng: 3 pairs on the phone | — |
| Q1 | **The small model is confidently wrong** on a number or a date | Medium | Minor | No escalation unless it admits it doesn't know [eval] R2, R13b | — | PM decision: send number and date facts to the cloud model when online (about ₹0.014, no search)? |
| Q2 | **A short hard "why" question stays on the phone** | Medium | Minor | "Complex" needs 14+ words and a cue word (`Router.complexCue`) [code] | — | Fine for the demo; the rule is one policy key |
| Q3 | **A long reasoning question with a number asks to confirm** | Low | Minor | G1 [eval] A14, R8 | — | Say yes |

## 5. Camera

| # | Failure | Likelihood | Severity | Today | Owner: fix | Product move |
|---|---|---|---|---|---|---|
| C1 | **A Hindi (Devanagari) poster**: can Apple's text reader read it? | Medium | Major (it can't misread its way into obeying: camera turns have no tools) | `automaticallyDetectsLanguage` is on. Devanagari support on iOS 26 is **not verified** ⚠ | Eng: log `supportedRecognitionLanguages()` on the phone and test a printed Hindi poster | Say plainly "I can't read Hindi text yet"; use an English or Hinglish poster |
| C2 | **Glare, an angle or small text** gives partial text, so the warning cues are missed | Medium | Minor (still no tools) | [code] | — | Hold the poster flat and close |
| C3 | **An OTP or PIN on a screen is read aloud** | Medium | Major (on the speaker; never sent to the cloud) | [eval] P16a | Eng: run the secret check on camera text and say "a 6-digit code" | — |

## 6. Decisions to back with numbers (Tech)

| # | Question | Why it matters |
|---|---|---|
| D1 | The brief says complex and live questions go to **"a cloud live voice model"**. We send text and speak the answer on the phone. Measure Gemini Live with **text in and audio out** (no user audio goes up): time to first audio, ₹ per reply, Hindi and Hinglish quality | It turns our deviation from the brief into a measured decision. B's own assistant runs on a Gemini Live model (`vision-hack/research/lenskart-numbers.md`) |
| D2 | **Cloud transcription** as a fallback when on-device recognition fails | See S1: privacy fails in exactly the failure case. Record the latency and ₹ too |

## 7. Decided

| Decision | Basis |
|---|---|
| **The app runs in the foreground, for the demo and for today's product scope** | PM decision after checking at the event, 19 Dec. The locked-phone CPU mode stays measured, not built |
| No vision add-on (557 MB) | It would see a poster's instruction before any rule could; risk of a memory kill |
| No cloud transcription | §1 |
