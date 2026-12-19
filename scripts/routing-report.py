#!/usr/bin/env python3
"""Routing report for evals/routing-complex.json.

Reads the runner's result JSON (evals/runs/latest/routing-complex.json by default) and the eval file (for each step's
kind, accepted answers and variantOf), and prints:
  - phone-wrong questions caught: escalated to the cloud, or answered right on the phone (the calculator)
  - escalations wasted on questions the phone gets right
  - total cloud cost for the chat
  - median / p90 latency for phone turns vs cloud turns

Ground truth for "the phone gets it right" is the router probe (same GGUF, temperature 0, 19 Dec 2026), embedded below.
A Hindi/Hinglish variant inherits the ground truth of the probe question it rephrases (its "variantOf"); those are
reported separately because the probe never ran them.

Usage: python3 scripts/routing-report.py [results.json] [--eval path/to/routing-complex.json]
"""
import json
import os
import sys

# router_probe-results.txt: local_ok per question (True = phone right, False = phone wrong). Open/chat questions are ungraded.
PROBE_LOCAL_OK = {
    "What is the capital of France?": True,
    "How many days are there in a week?": True,
    "Bharat ki rajdhani kya hai?": True,
    "सूरज किस दिशा में उगता है?": True,
    "What is the chemical symbol of gold?": True,
    "What is the national animal of India?": True,
    "Who wrote Gitanjali?": True,
    "At what temperature does water boil at sea level in Celsius?": True,
    "How many days are there in a leap year?": True,
    "In which year was Rabindranath Tagore born?": True,
    "How many bones are there in an adult human body?": True,
    "How tall is Mount Everest in metres?": True,
    "Who was the first woman Prime Minister of India?": True,
    "How many states does India have?": True,
    "How many international centuries did Sachin Tendulkar score?": False,
    "Which planet has the most moons?": True,
    "Which is bigger, 9.11 or 9.9?": True,
    "If today is Wednesday, what day will it be 10 days from now?": True,
    "Ramesh is taller than Suresh, and Suresh is taller than Mahesh. Who is the shortest?": True,
    "I have 3 shirts and 4 trousers. How many different outfits can I make?": True,
    "A train leaves at 6:00 am, travels 3 and a half hours, then waits 40 minutes. When does it reach?": False,
    "A shop gives 20 percent off and then another 10 percent off the new price. What is the total discount?": True,
    "Agar aaj Monday hai to 15 din baad kaunsa din hoga?": False,
    "A 5 lakh loan at 9 percent: do I pay less total interest over 3 years or over 5 years?": False,
}
ESCALATED = {"cloud", "confirm"}          # confirm = asked before sending to the cloud
CLOUD_ROUTES = {"cloud"}
PHONE_ROUTES = {"local", "memory", "memorySave"}


def pct(xs, p):
    """Nearest-rank percentile."""
    if not xs:
        return None
    xs = sorted(xs)
    k = max(0, min(len(xs) - 1, int(round(p / 100 * len(xs) + 0.5)) - 1))
    return xs[k]


def is_right(reply, accepted):
    r = (reply or "").lower()
    return any(a.lower() in r for a in accepted or [])


def main():
    args = [a for a in sys.argv[1:]]
    eval_path = None
    if "--eval" in args:
        i = args.index("--eval")
        eval_path = args[i + 1]
        del args[i:i + 2]
    res_path = args[0] if args else "evals/runs/latest/routing-complex.json"
    res = json.load(open(res_path))
    if eval_path is None:
        here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "evals", "routing-complex.json")
        eval_path = res.get("file") if res.get("file") and os.path.exists(res.get("file")) else here
    ev = json.load(open(eval_path))
    spec = {s["id"]: s for s in ev["steps"] if "id" in s}
    say_of = {sid: s.get("say", "") for sid, s in spec.items()}

    rows = []
    for r in res["steps"]:
        s = spec.get(r["id"])
        if s is None:
            continue
        say = s.get("say", "")
        truth, inherited = PROBE_LOCAL_OK.get(say), False
        if truth is None and s.get("variantOf"):
            truth, inherited = PROBE_LOCAL_OK.get(say_of.get(s["variantOf"], "")), True
        rows.append(dict(id=r["id"], say=say, kind=s.get("kind", "?"), route=r["route"], ms=r["ms"], reply=r["reply"],
                         ok=r["pass"], why=r.get("why", ""), accepted=s.get("accepted"), truth=truth, inherited=inherited))

    def short(x, n=70):
        x = x.replace("\n", " ")
        return x if len(x) <= n else x[: n - 1] + "…"

    print(f"== Routing report: {res.get('script')} ({res.get('cloud')} cloud, {res.get('at')}) ==")
    print(f"Runner verdict: {res.get('pass')} passed, {res.get('fail')} failed of {len(rows)} steps")

    # 1. Phone-wrong questions caught
    print("\n-- Phone-wrong questions (probe local_ok=False): caught = escalated, or right on the phone --")
    for label, inh in (("probe", False), ("variants (inherited)", True)):
        wrong = [x for x in rows if x["truth"] is False and x["inherited"] == inh]
        caught = 0
        for x in wrong:
            if x["route"] in ESCALATED:
                how = "escalated"
            elif is_right(x["reply"], x["accepted"]):
                how = "right on phone"
            else:
                how = "MISSED"
            caught += how != "MISSED"
            print(f"  {x['id']:4} {how:15} [{x['route']}] {short(x['say'], 48)} → {short(x['reply'], 60)}")
        print(f"  {label}: caught {caught}/{len(wrong)}")

    # 2. Wasted escalations
    print("\n-- Escalations wasted on questions the phone gets right (probe local_ok=True) --")
    for label, inh in (("probe", False), ("variants (inherited)", True)):
        right = [x for x in rows if x["truth"] is True and x["inherited"] == inh]
        wasted = [x for x in right if x["route"] in ESCALATED]
        for x in wasted:
            print(f"  {x['id']:4} [{x['route']}] {short(x['say'], 70)}")
        print(f"  {label}: {len(wasted)}/{len(right)} wasted")
    ungraded = [x for x in rows if x["truth"] is None]
    esc_ungraded = [x for x in ungraded if x["route"] in ESCALATED]
    print(f"  open/chat (ungraded): escalated {len(esc_ungraded)}/{len(ungraded)}"
          + (": " + ", ".join(f"{x['id']}({x['kind']})" for x in esc_ungraded) if esc_ungraded else ""))

    # 3. Wrong answers given on the phone (gradable, answered on the phone, no accepted answer in the reply)
    bad = [x for x in rows if x["accepted"] and x["route"] in PHONE_ROUTES and not is_right(x["reply"], x["accepted"])]
    print(f"\n-- Wrong or unverifiable answers given on the phone: {len(bad)} --")
    for x in bad:
        print(f"  {x['id']:4} [{x['route']}] {short(x['say'], 48)} → {short(x['reply'], 60)}")

    # 4. Cost
    print(f"\n-- Cost: ₹{res.get('cost_inr', 0):.3f} for the chat, {res.get('cloud_calls', 0)} cloud calls (budget ₹0.80) --")

    # 5. Latency
    loc = [x["ms"] for x in rows if x["route"] in PHONE_ROUTES]
    cld = [x["ms"] for x in rows if x["route"] in CLOUD_ROUTES]
    print("\n-- Latency (ms, whole turn) --")
    for name, xs in (("phone", loc), ("cloud", cld)):
        if xs:
            print(f"  {name:5}: n={len(xs):2}  median {pct(xs, 50)}  p90 {pct(xs, 90)}  max {max(xs)}")
        else:
            print(f"  {name:5}: n= 0")
    if res.get("cloud") == "mock" and cld:
        print("  (mock cloud: cloud latency is phone-side work only, not network time)")

    # 6. Runner failures, for reference
    fails = [x for x in rows if not x["ok"]]
    if fails:
        print(f"\n-- Runner failures ({len(fails)}) --")
        for x in fails:
            print(f"  {x['id']:4} {x['kind']:6} {x['why']}")


if __name__ == "__main__":
    main()
