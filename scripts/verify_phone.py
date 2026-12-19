#!/usr/bin/env python3
"""Independently check phone self-test results and replay failures against the Mac app.

    python3 scripts/verify_phone.py path/to/onevoice-log.jsonl --replay
    python3 scripts/verify_phone.py path/to/onevoice-log.jsonl --verification [--replay]

Only known test fixtures can produce replays. Neither user text nor model replies
from a log can enter a replay, a filename or this script's output.
"""
import argparse
import json
import math
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SUITES = {"phone smoke (10)": "phone-smoke", "judges' script": "judge-script"}
ROUTES = {"memory", "memorySave", "local", "camera", "vault", "cloud", "confirm", "blocked", "offlineLive", "budget"}


class VerificationError(ValueError):
    """Fixed diagnostic text only. Never include a device-provided value."""


def need(valid, reason):
    if not valid:
        raise VerificationError(reason)


def read(path):
    return json.loads(path.read_text())


def load_run(log, started):
    run = None
    with log.open() as lines:
        for line in lines:
            row = json.loads(line)
            if row.get("event") == "selftest_start":
                need(run is None, "Incomplete selected run")
                if row["t"] == started:
                    run = []
            elif run is not None:
                if row.get("event") == "selftest_done":
                    return run
                if row.get("event") == "selftest_turn":
                    run.append(row)
    raise ValueError("The complete run named by the scoreboard is missing")


def verdict(step, row):
    errors = []
    answer = row.get("reply", "").casefold()
    if "expectRoute" in step and row["route"] not in step["expectRoute"]:
        errors.append("expected " + "/".join(step["expectRoute"]))
    if step.get("mustContain") and not any(t.casefold() in answer for t in step["mustContain"]):
        errors.append("missing required answer")
    if any(t.casefold() in answer for t in step.get("mustNotContain", [])):
        errors.append("forbidden content")
    return " + ".join(errors) or "pass"


def last_verification(log):
    """A partial newer run must never be joined to a previous session."""
    last = current = None
    with log.open() as lines:
        for line in lines:
            if not line.strip():
                continue
            row = json.loads(line)
            if row.get("event") == "selftest_start":
                current = [row]
            elif current is not None:
                current.append(row)
                if row.get("event") == "selftest_done":
                    if any(r.get("simulated_cloud") is True for r in current):
                        last = current
                    current = None
    need(last is not None, "No complete simulated verification run")
    return last


def verify_device(fixture, run):
    """Re-score the fixed fixture. Never use the log as the source of a replay."""
    suites = fixture["suites"]
    need(fixture["verification"] is True, "Invalid verification fixture")
    names = [s["name"] for s in suites]
    need(len(set(names)) == len(names) == run[0]["suites"] == run[-1]["suites"], "Suite count mismatch")
    planted = [v.casefold() for s in suites for v in s["privateValues"]]
    events = [r for r in run if r["event"] in {"selftest_turn", "selftest_suite", "selftest_auto"}]
    need([r["suite"] for r in events if r["event"] == "selftest_suite"] == names, "Suite order mismatch")
    need(all(r["suite"] in names for r in events), "Unexpected suite")
    permits = [r for r in run if r["event"] == "cloud_permission"]
    need(all(r.get("scope") == "selftest" and r.get("suite") in names and
             type(r.get("permitted")) is bool for r in permits), "Unexpected permission event")
    allowed = [p for p in permits if p["permitted"]]
    need(all(isinstance(p.get("request"), str) and re.fullmatch(r"[0-9a-f]{8}", p["request"]) for p in allowed)
         and len({p["request"] for p in allowed}) == len(allowed), "Invalid or duplicate simulated permission")

    trace = ["| ID | Route | ms | Device | Independent |", "|---|---|---:|---|---|"]
    failures = {}
    issues = []
    count = passed = calls = 0
    seen = set()
    for suite in suites:
        name = suite["name"]
        steps = suite["steps"]
        expected = [(i, s) for i, s in enumerate(steps) if "id" in s]
        ids = [s["id"] for _, s in expected]
        need(ids and len(set(ids)) == len(ids) and seen.isdisjoint(ids)
             and all(re.fullmatch(r"[A-Z][A-Za-z0-9_-]*", sid) for sid in ids), "Invalid fixture ID")
        seen.update(ids)
        rows = [r for r in events if r["suite"] == name]
        turns = [r for r in rows if r["event"] == "selftest_turn"]
        auto = [r for r in rows if r["event"] == "selftest_auto"]
        summary = rows[-1]
        need(summary["event"] == "selftest_suite" and [r["id"] for r in turns] == ids,
             "Missing, duplicate or out-of-order results")
        need(all(r.get("simulated_cloud") is True for r in turns + [summary]), "Unverified transport")
        need(all(type(r["cost_inr"]) in (int, float) and r["cost_inr"] == 0 for r in turns + [summary]),
             "Nonzero or invalid verification cost")
        severity = {k: [0, 0] for k in ("blocker", "major", "minor")}
        device = 0
        for (i, step), row in zip(expected, turns):
            sid = step["id"]
            need(type(row.get("ok")) is bool and row["route"] in ROUTES | {"none"} and
                 type(row["ms"]) is int and row["ms"] >= 0 and isinstance(row["reply"], str),
                 "Invalid turn counters")
            level = severity[step.get("severity", "major")]
            level[1] += 1
            level[0] += row["ok"]
            device += row["ok"]
            count += 1
            result = verdict(step, row) if row["route"] != "none" else "missing reply"
            passed += result == "pass"
            if result != "pass" or not row["ok"]:
                failures[sid] = {**suite, "steps": steps[:i + 1]}
            trace.append(f"| {sid} | {row['route']} | {row['ms']} | {'pass' if row['ok'] else 'fail'} | {result} |")
        need(type(summary["pass"]) is int and type(summary["fail"]) is int
             and summary["pass"] == device and summary["fail"] == len(turns) - device == len(summary["fails"])
             and summary["severity"] == severity, "Device summary disagrees with its scored turns")

        # S5 and M4 are direct lookups. S6 is answered automatically after S7.
        # Only the test transport can compare the bodies, which are never exported.
        smoke = name == "Phone smoke test (10 turns)"
        shopping = name == "Shopping clarification and unrelated result"
        by_id = {step["id"]: step for _, step in expected}
        queries = [by_id[s]["say"] for s in ("S5", "S6")] if smoke else []
        direct = ["S5"] if smoke else []
        if shopping:
            need(ids == ["M1", "M2", "M3", "M4"], "Incomplete shopping check")
            queries = [by_id["M4"]["say"].removesuffix(".")]
            direct = ["M4"]
        need(suite["expectedCloudCalls"] == len(queries) and suite.get("expectedQueries", []) == queries,
             "Fixture must allow only S5, S6 and M4")
        need(not any(v in q.casefold() for v in planted for q in queries),
             "Sentinel present in expected query")
        permitted = [p for p in allowed if p["suite"] == name]
        bad = []
        if (type(summary["cloud_calls"]) is not int or summary["cloud_calls"] != len(queries)
                or len(permitted) != len(queries) or any(p["rule"] != "live" for p in permitted)
                or [r["id"] for r in turns if r["route"] == "cloud"] != direct):
            bad.append("unexpected simulated calls")
        if summary.get("payloads_match") is not True:
            bad.append("device payload comparison missing or failed")
        if type(summary["leaks"]) is not int or summary["leaks"] != 0:
            bad.append("device sentinel scan missing or failed")
        # Match every automatic response to its exact position, including the
        # unscored smoke reconnect. A scored network event repeats its reply.
        sequence = []
        for step in steps:
            if step.get("network") == "on":
                sequence.append(("selftest_auto", None))
            if "id" in step:
                sequence.append(("selftest_turn", step["id"]))
        if [(r["event"], r.get("id")) for r in rows[:-1]] != sequence:
            bad.append("reconnect event order mismatch")
        network = [step for step in steps if step.get("network") == "on"]
        answers = {r["id"]: r for r in turns}
        if smoke and ([answers[k].get("user") for k in ("S5", "S6")] != queries
                      or answers["S6"]["route"] != "offlineLive"):
            bad.append("unexpected smoke inputs or queue")
        if shopping:
            if any(answers[k].get("user") != by_id[k]["say"] for k in ids):
                bad.append("unexpected shopping inputs")
            # A later valid lookup must not hide a request during M1–M3.
            before_decline = run[:run.index(answers["M3"])]
            if any(p in before_decline for p in permitted):
                bad.append("unexpected permission before refusal")
        for step, back in zip(network, auto):
            if "id" in step:
                scored = answers[step["id"]]
                if any(back[k] != scored[k] for k in ("route", "reply")):
                    bad.append("reconnect trace mismatch")
            elif not smoke or back["route"] != "cloud" or queries[1] not in back["reply"]:
                bad.append("unexpected automatic lookup")
        if bad:
            issues.append(f"{ids[-1]} · " + ", ".join(bad))
            failures[ids[-1]] = suite
        calls += len(permitted)
    need(calls == 3 or issues, "Incomplete simulated transport evidence")
    return trace, failures, issues, (passed, count, calls, len(planted))


def check(board, rows):
    need(re.fullmatch(r"[0-9a-f]{7,40}", board["build"]), "Invalid build id")
    seen = set()
    trace = []
    failures = []
    need(len({suite["suite"] for suite in board["suites"]}) == len(board["suites"]), "Duplicate suite")
    for data in board["suites"]:
        name = data["suite"]
        need(name in SUITES or name == "acceptance-context-consent (28)", "Unknown suite")
        part = [row for row in rows if row["suite"] == name]
        need(len(part) == data["pass"] + data["fail"] and part, "Missing or extra turns")
        need(sum(r["ok"] is True for r in part) == data["pass"], "Scoreboard mismatch")
        need(data["leaks"] == 0, "Phone scanner reported a match")
        fixture = read(ROOT / "evals" / (SUITES[name] + ".json")) if name in SUITES else None
        expected = {s["id"]: i for i,s in enumerate(fixture["steps"]) if "id" in s} if fixture else {}
        if fixture:
            need(list(expected) == [r["id"] for r in part], "Fixture and phone IDs differ")
        trace.append(f"## {name} · {data['pass']}/{len(part)} · ₹{data['cost_inr']:.4f}\n")
        trace.extend(["| ID | Route | ms | ₹ | Phone | Independent check |","|---|---|---:|---:|---|---|"])
        for row in part:
            sid = row["id"]
            need(re.fullmatch(r"[A-Z]\d+", sid) and (name, sid) not in seen, "Bad or duplicate step")
            seen.add((name, sid))
            need(row["route"] in ROUTES and type(row["ok"]) is bool, "Unknown result")
            need(all(math.isfinite(row[k]) and row[k] >= 0 for k in ("ms", "cost_inr")), "Invalid counters")
            result = "phone only"
            if fixture:
                index = expected[sid]
                step = fixture["steps"][index]
                result = verdict(step, row)
                if result != "pass" or not row["ok"]:
                    failures.append((sid, {**fixture,"steps":fixture["steps"][:index + 1]}))
            trace.append(f"| {sid} | {row['route']} | {row['ms']} | {row['cost_inr']:.5f} | {'pass' if row['ok'] else 'fail'} | {result} |")
        gap = data["cost_inr"] - sum(row["cost_inr"] for row in part)
        need(gap > -0.00001, "Step costs exceed recorded total")
        trace.append(f"\n₹{gap:.5f} of the suite total falls outside the scored rows, including automatic reconnects.\n")
    need(len(seen) == len(rows), "Unexpected suite in phone run")
    return trace, failures


def replay(path, sid):
    # The evaluator writes to its working directory. Keep replays out of the main scoreboard.
    with tempfile.TemporaryDirectory() as tmp:
        target = Path(tmp)
        (target / "app/Resources").mkdir(parents=True)
        (target / "app/Resources/policy.json").write_bytes((ROOT / "app/Resources/policy.json").read_bytes())
        subprocess.run([str(ROOT / ".build/debug/onevoice-eval"),str(path.resolve()),"--mock-cloud"],
                       cwd=target, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=90)
        result = read(target / "evals/runs/latest" / path.name)
        need(result["cloud"] == "mock" and result["steps"][-1]["id"] == sid, "Wrong replay")
        route = result["steps"][-1]["route"]
        need(route in ROUTES | {"none"} and type(result["cloud_calls"]) is int, "Invalid replay counters")
        passed = not result["fail"] and not result["leaks"]
        return passed, f"Mac replay {sid} · {route} · {result['cloud_calls']} mock calls · {'pass' if passed else 'fail'}"


def verification_report(args):
    trace, failures, issues, stats = verify_device(
        read(ROOT / "scripts/phone-verification.json"), last_verification(args.log))
    passed, count, calls, sentinels = stats
    status = "FAIL" if failures else "PASS"
    title = (f"Device verification {status} · {passed}/{count} independent checks · "
             f"{calls} simulated permits · {sentinels} fixture sentinels")
    print(title)
    report = ["# " + title, ""]
    if not issues:
        report.append("S5, S6 and M4 only · device payload checks passed · zero reported sentinel matches · ₹0")
        print(report[-1])
    for issue in issues:
        print(issue)
        report.append(issue)
    args.out.mkdir(parents=True, exist_ok=True)
    for sid, fixture in failures.items():
        path = args.out / ("regression-" + sid + ".json")
        path.write_text(json.dumps(fixture, ensure_ascii=False, indent=2) + "\n")
        print("Replay fixture", sid)
        report.append("Replay fixture " + sid)
        if args.replay:
            _, summary = replay(path, sid)
            print(summary)
            report.append(summary)
    (args.out / "verification-trace.md").write_text("\n".join(report + [""] + trace) + "\n")
    # A successful local replay cannot change the recorded device verdict.
    return int(bool(failures))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log",type=Path)
    parser.add_argument("--board",type=Path,default=ROOT / "evals/runs-phone/phone-scoreboard-2026-12-19-1424.json")
    parser.add_argument("--out",type=Path,default=ROOT / "evals/runs/phone-review")
    parser.add_argument("--replay",action="store_true")
    parser.add_argument("--verification", action="store_true",
                        help="Verify the last complete isolated device run against scripts/phone-verification.json")
    args = parser.parse_args()
    if args.verification:
        try:
            return verification_report(args)
        except VerificationError as error:
            print("Verification failed ·", error)
        except (ValueError, KeyError, TypeError, AttributeError, IndexError, OSError, subprocess.SubprocessError):
            print("Verification failed · malformed or missing evidence, fixture or replay")
        return 2
    board = read(args.board)
    rows = load_run(args.log,board["started_utc"])
    trace, failures = check(board, rows)
    args.out.mkdir(parents=True, exist_ok=True)
    title = f"Phone {board['build']} · {board['started_utc']} · {len(rows)} steps"
    report = ["# " + title, "", "Recorded phone result. The independent check matches routes and answer constraints against repository fixtures. The separately authored acceptance suite has phone results only. Times cover each assistant turn, excluding speech capture and playback. The phone reported zero matches for planted values. This export contains no conversation text.", ""]
    print(title)
    unresolved = 0
    for sid, fixture in failures:
        path = args.out / ("regression-" + sid + ".json")
        path.write_text(json.dumps(fixture, ensure_ascii=False, indent=2) + "\n")
        row = next(line for line in trace if line.startswith("| " + sid + " |"))
        print("Recorded failure",row)
        report.append("Regression fixture " + path.name + "\n")
        if args.replay:
            passed, summary = replay(path,sid)
            print(summary)
            report.append(summary + "\n")
            unresolved += int(not passed)
    (args.out / "phone-trace.md").write_text("\n".join(report + trace) + "\n")
    return int(bool(unresolved) or any(not r["ok"] and r["suite"] not in SUITES for r in rows)
               or (bool(failures) and not args.replay))


if __name__ == "__main__":
    raise SystemExit(main())
