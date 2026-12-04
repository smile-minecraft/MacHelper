#!/bin/bash
# Same-machine, interleaved A/B benchmark for the history store.
#
# Materializes the PR base commit in tmp/history-perf/baseline, copies this branch's
# benchmark fixtures into it, then alternates the baseline and current benchmark runs for
# five rounds. Each run seeds the same deterministic 30-day database and reports the median
# of seven identical measurements per operation. The script reports the median of the round
# medians for every operation, the speedup, and any operation that regressed.
#
# Usage:
#   scripts/perf/history-benchmark.sh
#   MACHELPER_HISTORY_PERF_ROUNDS=5 MACHELPER_HISTORY_PERF_BASE=<commit> scripts/perf/history-benchmark.sh
#
# Run it under the machine-wide heavy lock so two agents do not benchmark at once:
#   .../scratchpad/heavy.sh scripts/perf/history-benchmark.sh
#
# Environment:
#   MACHELPER_HISTORY_PERF_ROUNDS  measured rounds per side (default 5, minimum 5)
#   MACHELPER_HISTORY_PERF_BASE    git commit for the baseline (default: merge-base with origin/main)
#   MACHELPER_HISTORY_PERF_KEEP=1  keep the seeded databases (debugging only)

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ROUNDS="${MACHELPER_HISTORY_PERF_ROUNDS:-5}"
SCRATCH="$ROOT/tmp/history-perf"
BASELINE="$SCRATCH/baseline"
FILTER="HistoryPerfBenchmarkTests"

if [ "$ROUNDS" -lt 5 ]; then
  echo "history-benchmark: rounds must be at least 5 (got $ROUNDS)" >&2
  exit 64
fi

if [ -n "${MACHELPER_HISTORY_PERF_BASE:-}" ]; then
  BASE="$MACHELPER_HISTORY_PERF_BASE"
elif git -C "$ROOT" rev-parse --verify --quiet origin/main >/dev/null; then
  BASE="$(git -C "$ROOT" merge-base HEAD origin/main)"
else
  BASE="$(git -C "$ROOT" merge-base HEAD main)"
fi

echo "history-benchmark: root=$ROOT"
echo "history-benchmark: baseline=$BASE rounds=$ROUNDS"

mkdir -p "$SCRATCH"
if [ ! -f "$BASELINE/.history-perf-base" ] || [ "$(cat "$BASELINE/.history-perf-base" 2>/dev/null)" != "$BASE" ]; then
  rm -rf "$BASELINE"
  mkdir -p "$BASELINE"
  git -C "$ROOT" archive "$BASE" | tar -x -C "$BASELINE"
  printf '%s\n' "$BASE" > "$BASELINE/.history-perf-base"
fi

# The benchmark fixtures are the same harness on both sides; only the production code differs.
cp "$ROOT/Tests/StorageTests/HistoryPerfSupport.swift" "$BASELINE/Tests/StorageTests/"
cp "$ROOT/Tests/StorageTests/HistoryPerfBenchmarkTests.swift" "$BASELINE/Tests/StorageTests/"

RESULTS="$SCRATCH/runs"
rm -rf "$RESULTS"
mkdir -p "$RESULTS"

run_side() {
  local side="$1" directory="$2" log="$3"
  echo "history-benchmark: round log $log" >&2
  (
    cd "$directory"
    MACHELPER_HISTORY_PERF=1 \
    MACHELPER_HISTORY_PERF_SIDE="$side" \
    MACHELPER_HISTORY_PERF_DIR="$SCRATCH/databases-$side" \
    MACHELPER_HISTORY_PERF_KEEP="${MACHELPER_HISTORY_PERF_KEEP:-0}" \
      swift test --filter "$FILTER" 2>&1 | tee "$log" >/dev/null
  )
  if ! grep -q 'HISTORY_PERF_RESULT ' "$log"; then
    echo "history-benchmark: $side run produced no HISTORY_PERF_RESULT (see $log)" >&2
    tail -20 "$log" >&2
    exit 1
  fi
}

for round in $(seq 1 "$ROUNDS"); do
  if [ $((round % 2)) -eq 1 ]; then
    run_side baseline "$BASELINE" "$RESULTS/round-$round-baseline.log"
    run_side current "$ROOT" "$RESULTS/round-$round-current.log"
  else
    run_side current "$ROOT" "$RESULTS/round-$round-current.log"
    run_side baseline "$BASELINE" "$RESULTS/round-$round-baseline.log"
  fi
  echo "history-benchmark: round $round/$ROUNDS done"
done

python3 - "$ROUNDS" "$RESULTS" "$SCRATCH" "$BASE" <<'PY'
import json
import os
import statistics
import sys
from datetime import datetime, timezone

rounds = int(sys.argv[1])
runs_dir = sys.argv[2]
scratch = sys.argv[3]
base = sys.argv[4]

sides = ("baseline", "current")
per_round = {side: [] for side in sides}

for round_number in range(1, rounds + 1):
    for side in sides:
        path = os.path.join(runs_dir, f"round-{round_number}-{side}.log")
        payload = None
        with open(path, "r", encoding="utf-8") as handle:
            for line in handle:
                if line.startswith("HISTORY_PERF_RESULT "):
                    payload = json.loads(line[len("HISTORY_PERF_RESULT "):])
        if payload is None:
            raise SystemExit(f"no HISTORY_PERF_RESULT in {path}")
        per_round[side].append(payload)

operations = sorted(per_round["baseline"][0]["operations"].keys())
summary = {}
for op in operations:
    medians = {}
    all_samples = {}
    for side in sides:
        round_medians = [run["operations"][op]["medianMs"] for run in per_round[side]]
        medians[side] = statistics.median(round_medians)
        all_samples[side] = [value for run in per_round[side]
                             for value in run["operations"][op]["samplesMs"]]
    baseline_ms = medians["baseline"]
    current_ms = medians["current"]
    speedup = baseline_ms / current_ms if current_ms > 0 else float("inf")
    summary[op] = {
        "baselineMedianMs": round(baseline_ms, 3),
        "currentMedianMs": round(current_ms, 3),
        "speedup": round(speedup, 3),
        "roundMedians": {
            side: [round(value, 3) for value in [run["operations"][op]["medianMs"]
                                                  for run in per_round[side]]]
            for side in sides
        },
        "allSamplesMs": {
            side: [round(value, 3) for value in all_samples[side]] for side in sides
        },
    }

seed = {
    side: {
        "medianMs": round(statistics.median([run["seedMs"] for run in per_round[side]]), 3),
        "roundMs": [round(run["seedMs"], 3) for run in per_round[side]],
    }
    for side in sides
}
timestamp = datetime.now(timezone.utc).isoformat()
payload = {
    "baseCommit": base,
    "rounds": rounds,
    "iterationsPerRound": per_round["current"][0]["iterations"],
    "timestamp": timestamp,
    "seed": seed,
    "operations": summary,
}
result_path = os.path.join(scratch, "results.json")
with open(result_path, "w", encoding="utf-8") as handle:
    json.dump(payload, handle, indent=2, sort_keys=True)
    handle.write("\n")

width = max(len(op) for op in operations)
print(f"{'operation'.ljust(width)}  baseline ms  current ms  speedup")
for op in sorted(operations, key=lambda name: summary[name]["baselineMedianMs"], reverse=True):
    row = summary[op]
    print(f"{op.ljust(width)}  {row['baselineMedianMs']:>10.3f}  {row['currentMedianMs']:>9.3f}  {row['speedup']:>6.2f}x")

print()
print("seed median (not part of the comparison): "
      f"baseline {seed['baseline']['medianMs']:.0f} ms, current {seed['current']['medianMs']:.0f} ms")
regressions = [op for op in operations if summary[op]["speedup"] < 1.0]
flat = [op for op in operations if 1.0 <= summary[op]["speedup"] < 1.05]
if regressions:
    print("regressions: " + ", ".join(f"{op} ({summary[op]['speedup']:.2f}x)" for op in regressions))
else:
    print("regressions: none")
if flat:
    print("within noise (<1.05x): " + ", ".join(flat))
print(f"history-benchmark: wrote {result_path}")
print("HISTORY_PERF_AB_RESULT " + json.dumps(payload, sort_keys=True))
PY
