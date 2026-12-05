#!/bin/bash
# Interleave two machelper binaries (A B A B …) so a busy machine does not favour whichever
# ran first. Prints the median seconds and the after/before ratio for each command.
#
#   scripts/perf/cli-ab-bench.sh --before PATH --after PATH --out FILE [--runs 5] [--cap SECONDS]
#
# Network catalog refresh is not part of this loop: `updates` on the after binary reads the
# catalog on disk. Time `brew update` separately and once; repeating it rewrites Homebrew's
# own cache and the later runs are no longer a cold refresh.
set -euo pipefail

before=""
after=""
out=""
runs=5
cap=45
root="$(cd "$(dirname "$0")/../.." && pwd)"
bench="$root/scripts/perf/cli-command-bench.sh"

usage() {
  echo "usage: $0 --before PATH --after PATH --out FILE [--runs N] [--cap SECONDS]" >&2
  exit 64
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --before) before="${2:-}"; shift 2 ;;
    --after) after="${2:-}"; shift 2 ;;
    --out) out="${2:-}"; shift 2 ;;
    --runs) runs="${2:-}"; shift 2 ;;
    --cap) cap="${2:-}"; shift 2 ;;
    *) usage ;;
  esac
done

[ -x "$before" ] && [ -x "$after" ] && [ -n "$out" ] || usage
mkdir -p "$(dirname "$out")"
work="$(mktemp -d "${TMPDIR:-/tmp}/machelper-cli-ab.XXXXXX")"
trap 'rm -rf "$work"' EXIT
: > "$out"

names=(
  "tweaks list" status security startup doctor report cable "windows list" "clean preview" updates
)
for name in "${names[@]}"; do
  for ((run = 1; run <= runs; run++)); do
    "$bench" --binary "$before" --label before --runs 1 --cap "$cap" --only "$name" --out "$work/before.json"
    "$bench" --binary "$after" --label after --runs 1 --cap "$cap" --only "$name" --out "$work/after.json"
    cat "$work/before.json" "$work/after.json" >> "$out"
  done
done

python3 - "$out" <<'PY'
import json, statistics, sys
rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
commands = []
for row in rows:
    if row["command"] not in commands:
        commands.append(row["command"])
print(f"{'command':<16} {'before':>10} {'after':>10} {'ratio':>8}  note")
for command in commands:
    def median(label):
        values = [row["seconds"] for row in rows if row["command"] == command and row["label"] == label]
        timeouts = sum(1 for row in rows if row["command"] == command and row["label"] == label and row["timedOut"])
        return (statistics.median(values) if values else float("nan"), len(values), timeouts)
    before, bn, bt = median("before")
    after, an, at = median("after")
    ratio = after / before if before else float("nan")
    note = []
    if bt or at:
        note.append(f"timeouts before={bt} after={at}")
    print(f"{command:<16} {before:10.3f} {after:10.3f} {ratio:8.2f}  {'; '.join(note)}")
    print(f"  n={bn}/{an}")
PY
