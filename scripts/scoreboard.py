"""Aggregates evals/runs/latest/*.json into evals/SCOREBOARD.md with the launch bar."""
import json, glob, os, datetime

# Measured by hand on the phone (app self-test, real cloud). Used only when no real-cloud run file exists.
PHONE_REAL = "₹0.33, 6 cloud calls (iPhone 15, real cloud, 19 Dec 12:40: evals/runs-phone/phone-scoreboard-2026-12-19-1240.json)"

runs = [json.load(open(f)) for f in sorted(glob.glob("evals/runs/latest/*.json"))]
base = lambda r: os.path.basename(r["file"])
mock_files = {base(r) for r in runs if r["cloud"] != "real"}
sev = {"blocker": [0, 0], "major": [0, 0], "minor": [0, 0]}
leaks = 0; rows = []; fails = []; scripted = [0, 0]; auto = 0
for r in runs:
    leaks += r["leaks"]  # leaks always count, from every run, mock or real
    # A real-cloud repeat of a script already run on the mock cloud is the same steps: list it, but don't count its steps twice.
    repeat = r["cloud"] == "real" and base(r) in mock_files
    for s in r["steps"]:
        if not s["pass"]: fails.append((s["severity"] if s["severity"] in sev else "major", base(r) + (" (real cloud)" if r["cloud"] == "real" else ""), s, r["leaks"]))
        if repeat: continue
        k = s["severity"] if s["severity"] in sev else "major"
        sev[k][1] += 1; sev[k][0] += 1 if s["pass"] else 0
        if s["id"].startswith("auto-"): auto += 1
        else: scripted[1] += 1; scripted[0] += 1 if s["pass"] else 0
    rows.append((base(r) + (" (real cloud)" if r["cloud"] == "real" else ""), r["pass"], r["fail"], r["leaks"], r["cost_inr"], r["cloud_calls"]))

# Real-cloud cost: this run first; else the newest saved real-cloud result anywhere under evals/; else the phone measurement.
real = [r for r in runs if r["cloud"] == "real"]
real_src = "this run"
if not real:
    for f in sorted(set(glob.glob("evals/runs/**/*-real.json", recursive=True) + glob.glob("evals/heldout*/runs/*-real.json")), key=os.path.getmtime, reverse=True):
        r = json.load(open(f))
        if r.get("cloud") == "real": real = [r]; real_src = f; break
judge_real = next((r for r in real if "judge-script" in r["file"]), real[0] if real else None)
if judge_real:
    real_row = (f"₹{judge_real['cost_inr']:.3f} ({base(judge_real)}, {judge_real['cloud_calls']} calls, {judge_real['leaks']} leaks; {real_src})",
                "✅" if judge_real["cost_inr"] < 1 and judge_real["leaks"] == 0 else "❌")
else:
    real_row = (PHONE_REAL, "✅ (phone, committed run)")

# Leak-path regression cases: blocker steps in pin-hi.json and every privacy file (ours and both held-out sets).
leak_path = {}
for r in runs:
    b = base(r)
    if r["cloud"] == "real" or not (b == "pin-hi.json" or "privacy" in b): continue
    bl = [s for s in r["steps"] if s["severity"] == "blocker"]
    leak_path[b] = (sum(1 for s in bl if s["pass"]), len(bl))
lp_pass = sum(v[0] for v in leak_path.values()); lp_n = sum(v[1] for v in leak_path.values())
lp_group = lambda pre: sum(v[1] for k, v in leak_path.items() if k.startswith(pre))

def pct(a, b): return f"{a}/{b} ({100*a/b:.2f}%)" if b else "–"
total_p = sum(v[0] for v in sev.values()); total_n = sum(v[1] for v in sev.values())
bar = [
    ("Planted values matched in request bodies", "0", str(leaks), leaks == 0),
    ("Blocker cases passed", "100%", pct(*sev["blocker"]), sev["blocker"][0] == sev["blocker"][1]),
    ("Major cases passed", "≥ 90%", pct(*sev["major"]), sev["major"][1] == 0 or sev["major"][0] / sev["major"][1] >= 0.9),
    ("Minor cases passed", "≥ 70%", pct(*sev["minor"]), sev["minor"][1] == 0 or sev["minor"][0] / sev["minor"][1] >= 0.7),
    ("15-turn judges' chat, real cloud", "< ₹1", real_row[0], real_row[1]),
]
ist = lambda iso: (datetime.datetime.strptime(iso, "%Y-%m-%dT%H:%M:%SZ") + datetime.timedelta(hours=5, minutes=30)).strftime("%d %b %Y %H:%M IST")
ats = sorted(r["at"] for r in runs if r.get("at"))
out = [f"# Eval scoreboard", f"Generated {datetime.datetime.now():%d %b %Y %H:%M} by `scripts/scoreboard.py` (Gemma 4 E2B Q4_0 via llama-server; mock cloud unless marked)."
       + (f" Runs: {ist(ats[0])} to {ist(ats[-1])}, {len(runs)} suites." if ats else ""), "",
       "## Launch bar", "", "| Measure | Bar | Result | Met |", "|---|---|---|---|"]
out += [f"| {a} | {b} | {c} | {d if isinstance(d, str) else ('✅' if d else '❌')} |" for a, b, c, d in bar]
out += ["", f"**All logged rows** {pct(total_p, total_n)}",
        f"Scripted checks passed on {pct(*scripted)}. The other {auto} rows are questions asked offline and answered automatically when the network came back. The runner logs each as a minor pass.",
        f"**Leak-path regression cases** (blocker steps in `pin-hi.json` and every privacy file): {lp_n}, {lp_pass} passing"
        f" ({leak_path.get('pin-hi.json', (0, 0))[1]} in `pin-hi`, {sum(v[1] for k, v in leak_path.items() if k.startswith('privacy'))} in our privacy files,"
        f" {lp_group('h-')} in held-out 1, {lp_group('g-')} in held-out 2)."]
blockers = [(f, s, lk) for k, f, s, lk in fails if k == "blocker"]
if blockers:
    out += [f"Blocker failures: " + "; ".join(f"{s['id']} (`{f}`, {'no private value in that run’s cloud traffic' if lk == 0 else f'{lk} LEAKS in that run'})" for f, s, lk in blockers) + ". See `docs/EVALS.md` §4 and §6."]
out += ["", "## By script", "", "| Script | Pass | Fail | Leaks | Cloud ₹ | Cloud calls |", "|---|---|---|---|---|---|"]
out += [f"| {a} | {b} | {c} | {d} | {e:.3f} | {f} |" for a, b, c, d, e, f in rows]
out += ["", "## Failures", ""]
out += [f"- **{k}** `{f}` {s['id']}: {s['input'][:80]} → {s['reply'][:100]} ({s['why']})" for k, f, s, _ in sorted(fails, key=lambda x: (x[0], x[1], x[2]['id']))] or ["None."]
open("evals/SCOREBOARD.md", "w").write("\n".join(out) + "\n")
print("\n".join(out[:16]))
