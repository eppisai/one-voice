#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
usage() {
    echo "Usage: ./scripts/context-demo.sh [--step] [FRIEND MOTHER CITY NEW_CITY]"
    echo "Example: ./scripts/context-demo.sh --step Lila Nisha Indore Surat"
    echo "Use four distinct fictional words, each with 3–24 English letters. No personal data."
}
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then usage; exit 0; fi
step=false
if [[ "${1:-}" == "--step" ]]; then step=true; shift; fi
if (( $# == 0 )); then set -- Mira Tara Pune Kochi; fi
if (( $# != 4 )); then usage >&2; exit 2; fi
for word in "$@"; do
    [[ "$word" =~ ^[A-Za-z]{3,24}$ ]] || { usage >&2; exit 2; }
done

tmp=$(mktemp -d -t onevoice-graph)
trap 'rm -rf "$tmp"' EXIT
echo "Building the Mac assistant locally. Network and model calls are disabled."
swiftc -j 6 -parse-as-library Sources/OneVoiceCore/*.swift scripts/context-demo.swift -o "$tmp/demo"
for stage in save read correct delete verify; do
    if [[ "$step" == true && "$stage" != save ]]; then read -r -p "Press Return to continue… " _; fi
    "$tmp/demo" "$stage" "$tmp/memory.json" "$@"
done
echo
echo "Verified across five processes. Temporary memory will now be removed."
