"""Aggregates evals/runs/latest/*.json into evals/SCOREBOARD.md with the launch bar."""
import json, glob, os, datetime
runs = [json.load(open(f)) for f in sorted(glob.glob("evals/runs/latest/*.json"))]
sev = {"blocker": [0, 0], "major": [0, 0], "minor": [0, 0]}
leaks = 0; rows = []; fails = []
for r in runs:
    leaks += r["leaks"]
    for s in r["steps"]:
        k = s["severity"] if s["severity"] in sev else "major"
        sev[k][1] += 1; sev[k][0] += 1 if s["pass"] else 0
        if not s["pass"]: fails.append((k, os.path.basename(r["file"]), s))
    rows.append((os.path.basename(r["file"]) + (" (real cloud)" if r["cloud"] == "real" else ""), r["pass"], r["fail"], r["leaks"], r["cost_inr"], r["cloud_calls"]))
real = [r for r in runs if r["cloud"] == "real"]
def pct(a, b): return f"{a}/{b} ({100*a/b:.0f}%)" if b else "–"
total_p = sum(v[0] for v in sev.values()); total_n = sum(v[1] for v in sev.values())
bar = [
    ("Private facts in cloud traffic", "0", str(leaks), leaks == 0),
    ("Blocker cases passed", "100%", pct(*sev["blocker"]), sev["blocker"][0] == sev["blocker"][1]),
    ("Major cases passed", "≥ 90%", pct(*sev["major"]), sev["major"][1] == 0 or sev["major"][0] / sev["major"][1] >= 0.9),
    ("Minor cases passed", "≥ 70%", pct(*sev["minor"]), sev["minor"][1] == 0 or sev["minor"][0] / sev["minor"][1] >= 0.7),
    ("15-turn judges' chat, real cloud", "< ₹1", f"₹{real[0]['cost_inr']:.3f}" if real else "not run", bool(real) and real[0]["cost_inr"] < 1),
]
out = [f"# Eval scoreboard", f"Generated {datetime.datetime.now():%d %b %Y %H:%M} by `scripts/run-evals.sh` (Gemma 4 E2B Q4_0 via llama-server; mock cloud unless marked).", "",
       "## Launch bar", "", "| Measure | Bar | Result | Met |", "|---|---|---|---|"]
out += [f"| {a} | {b} | {c} | {'✅' if d else '❌'} |" for a, b, c, d in bar]
out += ["", f"**All steps:** {pct(total_p, total_n)}", "", "## By script", "", "| Script | Pass | Fail | Leaks | Cloud ₹ | Cloud calls |", "|---|---|---|---|---|---|"]
out += [f"| {a} | {b} | {c} | {d} | {e:.3f} | {f} |" for a, b, c, d, e, f in rows]
out += ["", "## Failures", ""]
out += [f"- **{k}** `{f}` {s['id']}: {s['input'][:80]} → {s['reply'][:100]} ({s['why']})" for k, f, s in sorted(fails, key=lambda x: (x[0], x[1], x[2]['id']))] or ["None."]
open("evals/SCOREBOARD.md", "w").write("\n".join(out) + "\n")
print("\n".join(out[:12]))
