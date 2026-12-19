# Decision log (what we built, cut and why)

| # | Decision | Why | Trade-off accepted |
|---|---|---|---|
| D1 | Speech in and out always on the phone, in both modes | A spoken PIN must never travel as audio; the voice is identical online and offline ("one personality"); cloud voice costs ~₹5 per 15 turns vs ~₹0.2 | The cloud's warmer voice isn't used; we make the on-device voice as good as we can instead |
| D2 | The cloud is stateless: one rewritten question, no history, no memory | Switching modes can't lose context, and private facts can't ride along | Cloud answers can't use conversation context (the phone adds it) |
| D3 | Rules-based router, no model in the routing decision | Deterministic, testable, instant, explainable to judges | Some phrasings route wrongly; the eval set catches them |
| D4 | Secrets go to the keychain vault; the model never sees them | A fooled or chatty model can't leak what it never had | Revealing a PIN needs an explicit "yes" and a headset |
| D5 | Camera turns have no tools | Even if a poster fools the model, it can only speak | The user can't "do what the poster says" by voice; they must say it themselves |
| D6 | Serper for search, called by our own code, instead of built-in grounding | ₹0.09 vs ₹1.29–3.23 per search; our code sees and logs the exact query | One extra network hop (~1 s) |
| D7 | Gemini 3.5 Flash-Lite, paid tier | 1.3 s, good Hinglish, ~₹0.015 per answer; paid tier isn't used for training | Gemini 2.5 Flash-Lite is closed to new users |
| D8 | Whisper large-v3 turbo (Neural Engine) for Hindi; Apple en-IN for English and Hinglish | Apple has no offline Hindi recognizer on this phone; Whisper keeps the GPU free for Gemma | 626 MB more on the phone; first load compiles for minutes |
| D9 | Hold-to-talk button instead of a wake word | The text-matched wake word fired 2 of 6 times in the hall | One tap per turn |
| D10 | GPU on screen, CPU when locked | GPU is refused in the background; CPU keeps working at 10–14 tok/s under a CPU budget | The locked mode is slower and budgeted |
| Cut | Kokoro / Piper neural voices | Integration time; one consistent system voice first | Less natural voice |
| Cut | Glasses camera via Meta's toolkit | The brief says build for the phone camera; Meta's mic/tap APIs aren't publishable yet | Poster is read with the phone camera |
| Cut | Other Indian languages beyond Hindi | No offline recognizer on iOS for them | Bonus points left on the table |
