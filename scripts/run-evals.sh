#!/bin/bash
# Runs every eval script (mock cloud) plus the judges' script against the real cloud,
# then writes evals/SCOREBOARD.md. Needs llama-server with Gemma 4 E2B on port 8092.
set -u
cd "$(dirname "$0")/.."
rm -rf evals/runs/latest && mkdir -p evals/runs/latest
swift build -c debug --product onevoice-eval >/dev/null 2>&1 || { echo "build failed"; exit 1; }
for f in evals/*.json $( [ -z "${SKIP_HELDOUT:-}" ] && ls evals/heldout/*.json evals/heldout2/*.json 2>/dev/null ); do
  [ -f "$f" ] || continue
  case "$(basename "$f")" in e1-real.json) continue;; esac
  printf "%-36s" "$f"
  .build/debug/onevoice-eval "$f" --mock-cloud > "evals/runs/latest/$(basename "$f" .json).txt" 2>&1
  grep -E '^Steps:' "evals/runs/latest/$(basename "$f" .json).txt"
done
if [ "${1:-}" != "--no-real" ]; then
  echo "real cloud: judges' script"
  .build/debug/onevoice-eval evals/judge-script.json > evals/runs/latest/judge-script-real.txt 2>&1
  grep -E '^Steps:|Total cloud cost|Private values' evals/runs/latest/judge-script-real.txt
fi
python3 scripts/scoreboard.py
