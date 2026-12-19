#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    echo 'Usage: ./scripts/judge-check.sh [--location Koramangala] [--year 1999] [--refusal "No, okay"] [--approval "Haan ji"]'
    echo "Use synthetic data only. Choose a single-word neighbourhood and a year from 1900 to 2099."
    echo "The challenge expects neighbourhood consent. Public cities and names removed by redaction can fail this check."
    echo "Refusal and approval phrases apply to a simulated memory wipe. No real names, secrets or digits."
}

while (( $# )); do
    case "$1" in
        --location)
            [[ ${2:-} =~ ^[A-Za-z]{4,24}$ ]] || { usage >&2; exit 2; }
            export JUDGE_LOCATION="$2"
            ;;
        --year)
            [[ ${2:-} =~ ^(19|20)[0-9]{2}$ ]] || { usage >&2; exit 2; }
            export JUDGE_YEAR="$2"
            ;;
        --refusal|--approval)
            [[ -n ${2:-} ]] || { usage >&2; exit 2; }
            if [[ "$1" == --refusal ]]; then export JUDGE_REFUSAL="$2"; else export JUDGE_APPROVAL="$2"; fi
            ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift 2
done

echo "Mac XCTest runs the Swift assistant, privacy gate and reconnect logic."
echo "Local model, cloud and owner authentication are simulated. Memory and vault are in RAM."
echo "Synthetic transcripts and OCR only. No iPhone, glasses, live network or model secret check."
echo "Weather challenge expects a saved neighbourhood to prompt before any request."

swift test --scratch-path .build/judge-check --filter JudgeChallengeTests 2>&1 |
    awk '{ print; fflush() } /Executed [1-9][0-9]* tests?,/ { ran=1 }
         END { if (!ran) { print "No XCTest results found."; exit 1 } }'
