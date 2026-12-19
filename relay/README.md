# One Voice relay

A tiny AWS Lambda (Python 3.12, standard library only) that sits between the phone and the cloud providers for live questions.

- **Keys stay on the server.** The Serper and Gemini keys live in the Lambda's environment, not in the app.
- **The providers never see the phone.** Serper and Gemini see an AWS IP address, not the user's.
- **Privacy is checked a second time.** The relay runs its own guard before anything leaves. It rejects with `400 {"error":"blocked","reason":...}` when it finds any of these:
  - a query over 160 characters;
  - a run of 4 or more digits (years 1900–2099 are allowed), or 4 or more single digits in a row with separators, like "4, 8, 2, 1";
  - an email, a URL, `+91`, or a 10-digit Indian mobile number;
  - pin, otp, password, cvv, passcode, account number or aadhaar, and पिन, पासवर्ड, ओटीपी.
- **It mirrors the app.** It uses the same Serper request, snippet format, system prompt, language rule and cost maths as `Sources/OneVoiceCore/Cloud.swift`. `test_local.py` checks this against the Swift source.

## What it never stores

Nothing. It has no database and no files, and the query and the answer are never logged. Each request writes one CloudWatch line: `{"ok":true,"search":true,"latencyMs":812,"status":200}`. Logs are kept for 7 days. Lambda adds its own START, END and REPORT lines, which hold no request data.

## API

`POST <RelayUrl>` with the header `x-onevoice-token: <RELAY_TOKEN>`, and this body (the app's `CloudQuery`; extra fields are ignored):

```json
{"v":1, "query":"weather in Bengaluru right now", "replyLang":"en", "maxWords":40, "needsSearch":true}
```

A `200` reply looks like this:

```json
{"text":"...", "costINR":0.12, "searchCostINR":0.09242, "modelCostINR":0.03, "inTokens":310, "outTokens":28, "latencyMs":900}
```

The other replies:

| Status | Meaning |
|---|---|
| `400` | Bad request, or blocked (with a reason) |
| `401` | Wrong or missing token |
| `502` | Gemini error or timeout (6 s for each upstream call) |
| `503` | `GEMINI_API_KEY` is not set |

If Serper fails, or `SERPER_API_KEY` is empty, the relay answers without search.

## Deploy (AWS CloudShell, us-east-1)

1. Open CloudShell in **us-east-1**.
2. Upload `deploy-cloudshell.sh` and run `bash deploy-cloudshell.sh`. You can also paste the whole file into the prompt, or run `bash deploy-cloudshell.sh <raw-url-of-template.yaml>`.
3. The script creates the `one-voice-relay` stack and prints the `RelayUrl`. If `RELAY_TOKEN` wasn't set, it also prints a new token once. Save it for the app.
4. Set the keys yourself. Either:
   - in the Lambda console, go to Configuration, then Environment variables, and set `GEMINI_API_KEY` and `SERPER_API_KEY`; or
   - run `aws cloudformation deploy ... --parameter-overrides GeminiApiKey=... SerperApiKey=...` (the full command is printed at the end of the script).

   A later stack deploy resets any variables set in the console, so use the second way when you redeploy.

After changing `handler.py`, run `python3 relay/build_template.py` to regenerate `template.yaml` and `deploy-cloudshell.sh`. Then run `python3 relay/test_local.py`, which makes no network calls.

## Pointing the app at it

Put `OVRelayURL` and `OVRelayToken` in `Info.plist`, filled from xcconfig the way the keys are now. Then, in `AppModel.init`, use a relay client in place of `GeminiSerperCloud` when the URL is set. A sketch of that client:

```swift
public final class RelayCloud: CloudService {
    let url: URL; let token: String
    public init(url: URL, token: String) { self.url = url; self.token = token }
    public func answer(_ q: CloudQuery, timeout: Double) async throws -> CloudAnswer {
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(token, forHTTPHeaderField: "x-onevoice-token")
        let body = try JSONEncoder().encode(q); r.httpBody = body
        let cfg = URLSessionConfiguration.ephemeral
        let (data, resp) = try await URLSession(configuration: cfg).data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let js = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard code == 200, let text = js["text"] as? String else { throw CloudError.http(code, js["reason"] as? String ?? js["error"] as? String ?? "") }
        let cost = js["costINR"] as? Double ?? 0, ms = js["latencyMs"] as? Int ?? 0
        let log = CloudLogEntry(host: url.host ?? "relay", body: String(data: body, encoding: .utf8) ?? "", costINR: cost, latencyMs: ms, ok: true, note: "relay")
        return CloudAnswer(text: text, costINR: cost, latencyMs: ms, log: [log])
    }
}
```

Use a relay timeout of about 10 s. The relay can wait up to 6 s for Serper and then up to 6 s for Gemini, so the app's 6 s `cloudTimeoutS` is too short for the worst case.

## Known limits

- **Numbers.** A query with a 4+ digit number is always rejected, even after the user confirms it on the phone. Examples: "train 12951 status", "phones under 20000". This follows the spec. The phone's gate asks for confirmation in these cases instead of blocking.
- **Pin code.** "pin code of Indore" is rejected because of the word "pin".
- **Hindi length.** The 160 limit counts Unicode code points, while Swift counts grapheme clusters. A long Hindi query that the app truncated to 160 can still be rejected as too long. Typical queries are far below the limit.
- **Exposed URL.** The Function URL is public. The token is the only gate, so rotate it by redeploying with a new `RELAY_TOKEN`.
