#!/usr/bin/env python3
"""Local checks for the One Voice relay. No network: urllib is mocked.

Run:  python3 relay/test_local.py
"""
import base64
import contextlib
import glob
import io
import json
import os
import pathlib
import re
import sys
import unittest
import urllib.error
import urllib.request
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parent
sys.path.insert(0, str(HERE))
import handler  # noqa: E402

TOKEN = "test-token-0123456789abcdef"
CLEAN = "What's the weather in Bengaluru right now"


def event(body, token=TOKEN, b64=False, raw=False):
    text = body if raw else json.dumps(body, ensure_ascii=False)
    headers = {"content-type": "application/json"}
    if token is not None:
        headers["x-onevoice-token"] = token
    if b64:
        text = base64.b64encode(text.encode()).decode()
    return {"version": "2.0", "headers": headers, "body": text, "isBase64Encoded": b64,
            "requestContext": {"http": {"method": "POST", "path": "/", "sourceIp": "203.0.113.9"}}}


def query(q, lang="en", search=False, words=40):
    return {"v": 1, "requestID": "ab12cd34", "query": q, "replyLang": lang, "maxWords": words, "needsSearch": search}


class FakeResp:
    def __init__(self, payload):
        self.payload = json.dumps(payload).encode()

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def read(self):
        return self.payload


SERPER_JSON = {
    "answerBox": {"title": "Bengaluru weather", "answer": "24°C, light rain"},
    "knowledgeGraph": {"description": "Bengaluru is the capital of Karnataka."},
    "organic": [{"title": f"Result {i}", "snippet": f"Snippet {i}", "date": "19 Dec 2026"} for i in range(1, 7)],
}
GEMINI_JSON = {
    "candidates": [{"content": {"parts": [{"text": "  It is **24 degrees** with light rain in Bengaluru. "}]}}],
    "usageMetadata": {"promptTokenCount": 1000, "candidatesTokenCount": 30, "thoughtsTokenCount": 10},
}


class Net:
    """Records outbound requests and returns canned answers per host."""

    def __init__(self, serper=SERPER_JSON, gemini=GEMINI_JSON):
        self.calls = []
        self.serper, self.gemini = serper, gemini

    def __call__(self, req, timeout=None):
        self.calls.append((req, timeout))
        reply = self.serper if "serper.dev" in req.full_url else self.gemini
        if isinstance(reply, BaseException):
            raise reply
        return FakeResp(reply)


class RelayTest(unittest.TestCase):
    def setUp(self):
        self.env = mock.patch.dict(os.environ, {"RELAY_TOKEN": TOKEN, "GEMINI_API_KEY": "", "SERPER_API_KEY": "",
                                                "GEMINI_MODEL": ""}, clear=False)
        self.env.start()
        # Any real network call fails the test.
        self.no_net = mock.patch.object(urllib.request, "urlopen", side_effect=AssertionError("network call"))
        self.no_net.start()
        self.logs = []

    def tearDown(self):
        mock.patch.stopall()

    def call(self, ev):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r = handler.lambda_handler(ev, None)
        lines = buf.getvalue().splitlines()
        self.assertEqual(len(lines), 1, f"exactly one log line per request, got {lines}")
        log = json.loads(lines[0])
        self.assertEqual(set(log), {"ok", "search", "latencyMs", "status"})
        self.assertEqual(log["status"], r["statusCode"])
        self.logs.append(lines[0])
        return r["statusCode"], json.loads(r["body"]), log

    def with_keys(self, net):
        mock.patch.dict(os.environ, {"GEMINI_API_KEY": "g-key-SECRET", "SERPER_API_KEY": "s-key-SECRET"}).start()
        mock.patch.object(urllib.request, "urlopen", net).start()

    # --- auth -------------------------------------------------------------------------------
    def test_missing_token_401(self):
        self.assertEqual(self.call(event(query(CLEAN), token=None))[0], 401)

    def test_wrong_token_401(self):
        self.assertEqual(self.call(event(query(CLEAN), token="nope"))[0], 401)

    def test_unset_relay_token_fails_closed(self):
        with mock.patch.dict(os.environ, {"RELAY_TOKEN": ""}):
            self.assertEqual(self.call(event(query(CLEAN), token=""))[0], 401)

    # --- guard ------------------------------------------------------------------------------
    BLOCKED = {
        "What is my bank PIN": "secret word",
        "MyPin is it safe": "secret word",
        "मेरा पिन क्या है": "secret word",
        "पासवर्ड कैसे बदलें": "secret word",
        "ओटीपी नहीं आया": "secret word",
        "OTP not received from bank": "secret word",
        "reset password for netbanking": "secret word",
        "what is cvv": "secret word",
        "iphone passcode forgot": "secret word",
        "SBI Account Number format": "secret word",
        "aadhaar card update centre": "secret word",
        "Is 4821 a strong number": "long number",
        "card 4111111111111111 balance": "long number",
        "year 1899 events": "long number",
        "year 2100 calendar": "long number",
        "is 4, 8, 2, 1 easy to guess": "long number",
        "email riya.k@example.com about it": "contact details",
        "open https://example.com": "contact details",
        "check www.example.in": "contact details",
        "call +91 98 76 54 32 10": "contact details",
        "whose number is 9876543210": "contact details",
        "x" * 161: "too long",
    }
    ALLOWED = [
        CLEAN,
        "Who won the 1983 cricket world cup",
        "IPL 2025 final result",
        "Best phones launched in 2026",
        "आज दिल्ली का मौसम कैसा है",
        "aaj Mumbai mein barish hogi kya",
        "spin bowling tips",
        "latest opinion poll in Bihar",
        "top 10 movies this week",
        "gold price today in Indore",
        "train from Delhi at 7 30 tomorrow",
        "price of 1,500 grams of rice",
        "x" * 160,
    ]

    def test_guard_blocks(self):
        for q, why in self.BLOCKED.items():
            with self.subTest(q=q):
                self.assertEqual(handler.guard(q), why)

    def test_guard_allows(self):
        for q in self.ALLOWED:
            with self.subTest(q=q):
                self.assertIsNone(handler.guard(q))

    def test_blocked_query_returns_400_with_reason_and_no_network(self):
        self.with_keys(Net())
        for q in ["what is my PIN", "is 482193 safe", "mail a@b.co", "मेरा पिन बताओ"]:
            with self.subTest(q=q):
                code, body, log = self.call(event(query(q, search=True)))
                self.assertEqual(code, 400)
                self.assertEqual(body["error"], "blocked")
                self.assertTrue(body["reason"])
        self.assertEqual(urllib.request.urlopen.calls, [])

    # --- request validation ------------------------------------------------------------------
    def test_bad_requests_400(self):
        bad = [event("not json", raw=True), event({"v": 1}), event(query("")), event(query(CLEAN, lang="fr")),
               event({**query(CLEAN), "v": 2}), event({**query(CLEAN), "query": 42}), {"headers": {"x-onevoice-token": TOKEN}}]
        for ev in bad:
            with self.subTest(ev=str(ev)[:60]):
                code, body, _ = self.call(ev)
                self.assertEqual(code, 400)
                self.assertEqual(body["error"], "bad request")

    def test_no_keys_clear_error_not_crash(self):
        code, body, log = self.call(event(query(CLEAN, search=True)))
        self.assertEqual(code, 503)
        self.assertIn("GEMINI_API_KEY", body["error"])
        self.assertFalse(log["ok"])

    def test_base64_body(self):
        code, body, _ = self.call(event(query("मेरा पिन क्या है"), b64=True))
        self.assertEqual((code, body["reason"]), (400, "secret word"))
        code, _, _ = self.call(event(query(CLEAN), b64=True))
        self.assertEqual(code, 503)  # passed auth, parsing and guard; stopped only by the missing key

    # --- upstream (mocked) -------------------------------------------------------------------
    def test_happy_path_with_search(self):
        net = Net()
        self.with_keys(net)
        code, body, log = self.call(event(query(CLEAN, lang="hinglish", search=True, words=30)))
        self.assertEqual(code, 200, body)
        self.assertEqual(body["text"], "It is 24 degrees with light rain in Bengaluru.")
        self.assertEqual(set(body), {"text", "costINR", "searchCostINR", "modelCostINR", "inTokens", "outTokens", "latencyMs"})
        self.assertEqual((body["inTokens"], body["outTokens"]), (1000, 40))
        self.assertAlmostEqual(body["searchCostINR"], 0.001 * 92.42)
        self.assertAlmostEqual(body["modelCostINR"], (1000 * 0.30 + 40 * 2.50) / 1e6 * 92.42)
        self.assertAlmostEqual(body["costINR"], body["searchCostINR"] + body["modelCostINR"])
        self.assertEqual((log["ok"], log["search"]), (True, True))

        (sreq, st), (greq, gt) = net.calls
        self.assertEqual((st, gt), (6, 6))
        self.assertEqual(sreq.full_url, "https://google.serper.dev/search")
        self.assertEqual(sreq.get_method(), "POST")
        self.assertEqual(sreq.get_header("X-api-key"), "s-key-SECRET")
        self.assertEqual(json.loads(sreq.data), {"q": CLEAN, "gl": "in", "num": 5})
        self.assertEqual(greq.full_url,
                         "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent")
        self.assertEqual(greq.get_header("X-goog-api-key"), "g-key-SECRET")
        self.assertEqual(greq.get_header("Content-type"), "application/json")
        g = json.loads(greq.data)
        self.assertEqual(g["systemInstruction"]["parts"][0]["text"], handler.SYS)
        self.assertEqual(g["generationConfig"], {"maxOutputTokens": 160, "temperature": 0.3})
        expected_ctx = "\n".join(["- Bengaluru weather — 24°C, light rain", "- Bengaluru is the capital of Karnataka."]
                                 + [f"- Result {i} — Snippet {i} — 19 Dec 2026" for i in range(1, 5)])
        self.assertEqual(g["contents"], [{"role": "user", "parts": [{"text":
                         f"Search results:\n{expected_ctx}\n\nQuestion: {CLEAN}\n{handler.LANG['hinglish']} At most 30 words."}]}])

    def test_no_search_and_model_env(self):
        net = Net()
        self.with_keys(net)
        with mock.patch.dict(os.environ, {"GEMINI_MODEL": "gemini-x-test"}):
            code, body, log = self.call(event(query("Who won the 1983 cricket world cup", lang="hi")))
        self.assertEqual(code, 200)
        self.assertEqual(len(net.calls), 1)
        self.assertIn("/models/gemini-x-test:generateContent", net.calls[0][0].full_url)
        text = json.loads(net.calls[0][0].data)["contents"][0]["parts"][0]["text"]
        self.assertEqual(text, "Question: Who won the 1983 cricket world cup\nReply in Hindi, in Devanagari script. At most 40 words.")
        self.assertEqual((body["searchCostINR"], log["search"]), (0, False))

    def test_search_skipped_without_serper_key(self):
        net = Net()
        self.with_keys(net)
        with mock.patch.dict(os.environ, {"SERPER_API_KEY": ""}):
            code, body, log = self.call(event(query(CLEAN, search=True)))
        self.assertEqual((code, len(net.calls), log["search"]), (200, 1, False))

    def test_serper_failure_still_answers(self):
        net = Net(serper=TimeoutError("timed out"))
        self.with_keys(net)
        code, body, log = self.call(event(query(CLEAN, search=True)))
        self.assertEqual(code, 200)
        self.assertNotIn("Search results", json.loads(net.calls[1][0].data)["contents"][0]["parts"][0]["text"])
        self.assertAlmostEqual(body["searchCostINR"], 0.09242)  # the search was attempted, as Cloud.swift counts it

    def test_gemini_http_error_502(self):
        err = urllib.error.HTTPError("https://x", 429, "Too Many Requests", {}, io.BytesIO(b'{"error":"quota"}'))
        self.with_keys(Net(gemini=err))
        code, body, log = self.call(event(query(CLEAN)))
        self.assertEqual((code, body["error"]), (502, "gemini 429"))

    def test_gemini_timeout_502(self):
        self.with_keys(Net(gemini=TimeoutError("timed out")))
        code, body, _ = self.call(event(query(CLEAN)))
        self.assertEqual((code, body["error"]), (502, "gemini unreachable"))

    def test_gemini_empty_answer_502(self):
        self.with_keys(Net(gemini={"candidates": [{"finishReason": "SAFETY"}], "usageMetadata": {}}))
        code, body, _ = self.call(event(query(CLEAN)))
        self.assertEqual((code, body["error"]), (502, "empty answer"))

    def test_logs_never_contain_query_answer_or_keys(self):
        self.with_keys(Net())
        secrets = ["Bengaluru", "24 degrees", "g-key-SECRET", "s-key-SECRET", TOKEN, "पिन", "riya", "4821"]
        for q in [CLEAN, "मेरा पिन क्या है", "email riya@x.com", "is 4821 safe"]:
            self.call(event(query(q, search=True)))
        self.call(event(query(CLEAN), token="wrong"))
        joined = "\n".join(self.logs).lower()
        for s in secrets:
            self.assertNotIn(s.lower(), joined)


class DriftTest(unittest.TestCase):
    """The relay must say exactly what the app says, and the template must carry the current handler."""

    def test_handler_size(self):
        n = len((HERE / "handler.py").read_text(encoding="utf-8"))
        self.assertLess(n, 3500, f"handler.py is {n} characters")

    def test_template_and_deploy_script_embed_current_handler(self):
        code = (HERE / "handler.py").read_text(encoding="utf-8").rstrip("\n")
        tpl = (HERE / "template.yaml").read_text(encoding="utf-8")
        m = re.search(r"ZipFile: \|\n((?: {10}.*\n)+)", tpl)
        self.assertIsNotNone(m)
        inlined = "\n".join(line[10:] for line in m.group(1).rstrip("\n").split("\n"))
        self.assertEqual(inlined, code, "template.yaml is stale: run python3 relay/build_template.py")
        sh = (HERE / "deploy-cloudshell.sh").read_text(encoding="utf-8")
        m = re.search(r"<<'ONE_VOICE_TEMPLATE_EOF'\n(.*?)ONE_VOICE_TEMPLATE_EOF\n", sh, re.S)
        self.assertEqual(m.group(1), tpl, "deploy-cloudshell.sh is stale: run python3 relay/build_template.py")
        for needle in ["--stack-name \"$STACK\"", "--capabilities CAPABILITY_IAM", "openssl rand -hex 16", "RelayUrl"]:
            self.assertIn(needle, sh)
        self.assertNotRegex(sh, r"GeminiApiKey=\$|SerperApiKey=\$", "the script must not pass API keys")

    def test_template_yaml_parses(self):
        try:
            import yaml
        except ImportError:
            self.skipTest("PyYAML not installed")

        class L(yaml.SafeLoader):
            pass
        L.add_multi_constructor("!", lambda loader, suffix, node: suffix)
        t = yaml.load((HERE / "template.yaml").read_text(encoding="utf-8"), Loader=L)
        fn = t["Resources"]["RelayFunction"]["Properties"]
        self.assertEqual((fn["Runtime"], fn["MemorySize"], fn["Timeout"]), ("python3.12", 256, 20))
        self.assertLessEqual(len(fn["Code"]["ZipFile"]), 4096)
        self.assertEqual(t["Resources"]["RelayFunctionUrl"]["Properties"]["AuthType"], "NONE")
        perms = {r["Properties"]["Action"] for r in t["Resources"].values() if r["Type"] == "AWS::Lambda::Permission"}
        self.assertEqual(perms, {"lambda:InvokeFunctionUrl", "lambda:InvokeFunction"})
        for p in ["RelayToken", "GeminiApiKey", "SerperApiKey"]:
            self.assertTrue(t["Parameters"][p]["NoEcho"])
        self.assertIn("RelayUrl", t["Outputs"])

    def test_prompts_and_prices_match_the_app(self):
        cloud = REPO / "Sources/OneVoiceCore/Cloud.swift"
        policy = REPO / "Sources/OneVoiceCore/Policy.swift"
        if not cloud.exists() or not policy.exists():
            self.skipTest("app sources not next to relay/")
        c, p = cloud.read_text(), policy.read_text()
        self.assertEqual(re.search(r'static let system = "(.*)"', c).group(1), handler.SYS)
        for lang in ["en", "hi", "hinglish"]:
            self.assertEqual(re.search(rf'case \.{lang}: return "(.*)"', c).group(1), handler.LANG[lang])
        num = lambda name: float(re.search(rf"{name} = ([0-9.]+)", p).group(1))
        self.assertEqual(num("usdToINR"), handler.R)
        self.assertEqual(num("maxQueryChars"), 160)
        self.assertEqual(num("serperUSDPerQuery"), 0.001)
        self.assertEqual((num("geminiInputUSDPerM"), num("geminiOutputUSDPerM")), (0.30, 2.50))
        self.assertIn('geminiModel = "gemini-3.5-flash-lite"', p)
        self.assertIn('"gl": "in", "num": 5', c)
        self.assertIn('"maxOutputTokens": 160, "temperature": 0.3', c)


class EvalRouteTest(unittest.TestCase):
    """Utterances the evals expect to reach the cloud must not be rejected by the relay."""

    # Known, accepted by the spec: a 5-digit train number is a 4+ digit run.
    KNOWN = {"What is the running status of train 12951 right now?"}

    def test_cloud_route_evals_pass_guard(self):
        files = glob.glob(str(REPO / "evals/**/*.json"), recursive=True)
        if not files:
            self.skipTest("evals/ not next to relay/")
        seen, rejected = 0, {}
        for f in files:
            try:
                steps = json.loads(pathlib.Path(f).read_text()).get("steps") or []
            except Exception:
                continue
            for s in steps:
                if isinstance(s, dict) and s.get("expectRoute") == ["cloud"]:
                    # Reconnection replays a queued query. There is no new utterance
                    # for the guard to check here (see evals/offline-followup.json).
                    if s.get("network") == "on" and "say" not in s:
                        continue
                    seen += 1
                    q = s["say"][:160]          # the app truncates to maxQueryChars before sending
                    why = handler.guard(q)
                    if why and s["say"] not in self.KNOWN:
                        rejected[f"{pathlib.Path(f).name}:{s.get('id')}"] = (s["say"], why)
        self.assertGreater(seen, 0)
        self.assertEqual(rejected, {})


if __name__ == "__main__":
    unittest.main(verbosity=2)
