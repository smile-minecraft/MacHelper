#!/bin/bash
# Benchmark the duplicate search (`machelper duplicates`) on a fixed, generated fixture.
#
# The fixture is deterministic: the same seed always writes the same bytes, so two binaries can be
# compared on identical input. It has three parts:
#
#   lookalikes  Many files in a handful of sizes, every one with different content. This is what a
#               real folder of photos, videos and caches looks like to a duplicate search: the size
#               filter keeps them all and only content can rule them out.
#   mixed       Duplicate families, 200 files sharing a 4 KB header, pairs that differ only in the
#               last byte, hard links, and symlinks including a dangling one.
#   (both)      The lookalikes are also the source of the hard links and symlinks, so the whole
#               fixture is one tree.
#
# Usage:
#   scripts/perf/duplicates-bench.sh --workload lookalikes --runs 5
#   scripts/perf/duplicates-bench.sh --workload mixed --baseline tmp/baseline/.build/release/machelper
#
# Options:
#   --baseline PATH   Old binary. With it, both binaries run alternately (A B A B …) and the median
#                     of each is reported.
#   --current PATH    Binary to measure (default: this worktree's release build).
#   --fixture DIR     Fixture directory (default: tmp/duplicates-bench).
#   --workload NAME   lookalikes (default), mixed, or both.
#   --runs N          Measured runs per binary (default: 5).
#   --min-size MB     Passed to `duplicates --min-size` (default: 0.05, i.e. ~52 KB).
#   --regenerate      Rebuild the fixture even if it is already there.
#   --build           Build the current binary in release before measuring.
#   -h, --help        Show this help.
#
# Every build and measured command runs through $HEAVY_LOCK when it is set, so this machine's
# two-slot heavy-command rule holds for benchmarks too.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FIXTURE="$ROOT/tmp/duplicates-bench"
WORKLOAD="lookalikes"
RUNS=5
MIN_SIZE_MB="0.05"
BASELINE=""
CURRENT=""
REGENERATE=0
BUILD=0
SEED=20261204

usage() { sed -n '2,36p' "$0" | sed 's/^# \{0,1\}//'; }

while [ "$#" -gt 0 ]; do
    case "$1" in
        --baseline) BASELINE="$2"; shift 2 ;;
        --current) CURRENT="$2"; shift 2 ;;
        --fixture) FIXTURE="$2"; shift 2 ;;
        --workload) WORKLOAD="$2"; shift 2 ;;
        --runs) RUNS="$2"; shift 2 ;;
        --min-size) MIN_SIZE_MB="$2"; shift 2 ;;
        --regenerate) REGENERATE=1; shift ;;
        --build) BUILD=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage >&2; exit 64 ;;
    esac
done

case "$WORKLOAD" in
    lookalikes|mixed|both) ;;
    *) echo "--workload must be lookalikes, mixed or both" >&2; exit 64 ;;
esac

mkdir -p "$ROOT/tmp"
heavy() {
    if [ -n "${HEAVY_LOCK:-}" ]; then "$HEAVY_LOCK" "$@"; else "$@"; fi
}

if [ "$BUILD" = 1 ] || [ -z "$CURRENT" ]; then
    heavy swift build -c release --package-path "$ROOT" >/dev/null
fi
[ -n "$CURRENT" ] || CURRENT="$(swift build -c release --package-path "$ROOT" --show-bin-path)/machelper"
[ -x "$CURRENT" ] || { echo "not executable: $CURRENT" >&2; exit 66; }
if [ -n "$BASELINE" ]; then
    [ -x "$BASELINE" ] || { echo "not executable: $BASELINE" >&2; exit 66; }
fi

generate() {
    local dir="$1"
    rm -rf "$dir"
    mkdir -p "$dir"
    python3 - "$dir" "$SEED" <<'PY'
import os, random, sys

root, seed = sys.argv[1], int(sys.argv[2])
rng = random.Random(seed)
sizes = [64 << 10, 96 << 10, 128 << 10, 160 << 10, 256 << 10]

def write(path, data, stamp):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)
    os.utime(path, (stamp, stamp))

stamp = 1_700_000_000

# Lookalikes: a handful of sizes, every file different.
lookalikes = []
for i in range(3200):
    data = rng.randbytes(sizes[rng.randrange(len(sizes))])
    path = os.path.join(root, "lookalikes", f"d{i % 16}", f"f{i:05d}.bin")
    write(path, data, stamp)
    stamp += 17
    lookalikes.append(path)

# Independent copies of the same bytes.
for family in range(24):
    data = rng.randbytes(256 << 10)
    for copy in range(3):
        write(os.path.join(root, "mixed", "duplicates", f"set{family:02d}", f"copy{copy}.bin"), data, stamp)
        stamp += 17

# A shared 4 KB header: the opening block alone cannot separate these.
header = b"MacHelper benchmark header block" * 128  # exactly 4 KiB
for i in range(200):
    write(os.path.join(root, "mixed", "headers", f"h{i:04d}.bin"),
          header + rng.randbytes((128 << 10) - len(header)), stamp)
    stamp += 17

# Pairs that differ in the last byte only.
for i in range(60):
    data = bytearray(rng.randbytes(192 << 10))
    write(os.path.join(root, "mixed", "tails", f"t{i:04d}-a.bin"), bytes(data), stamp)
    stamp += 17
    data[-1] ^= 0xFF
    write(os.path.join(root, "mixed", "tails", f"t{i:04d}-b.bin"), bytes(data), stamp)
    stamp += 17

# Hard links onto lookalikes, and symlinks (one dangling).
for i in range(40):
    os.makedirs(os.path.join(root, "mixed", "hardlinks"), exist_ok=True)
    os.link(lookalikes[i], os.path.join(root, "mixed", "hardlinks", f"l{i:03d}.bin"))
os.makedirs(os.path.join(root, "mixed", "symlinks"), exist_ok=True)
for i in range(20):
    os.symlink(lookalikes[i], os.path.join(root, "mixed", "symlinks", f"s{i:03d}.bin"))
os.symlink(os.path.join(root, "mixed", "missing"), os.path.join(root, "mixed", "symlinks", "dangling.bin"))
PY
}

if [ "$REGENERATE" = 1 ] || [ ! -d "$FIXTURE/lookalikes" ] || [ ! -d "$FIXTURE/mixed" ]; then
    echo "generating fixture in $FIXTURE" >&2
    generate "$FIXTURE"
fi

# Wall time of one command in seconds. The command's own output is discarded; only the time is
# printed, measured around the child process (not the shell).
measure() {
    python3 - "$@" <<'PY'
import subprocess, sys, time
start = time.monotonic()
subprocess.run(sys.argv[1:], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print(f"{time.monotonic() - start:.3f}")
PY
}

median() {
    python3 -c '
import statistics, sys
values = sorted(float(v) for v in sys.argv[1:])
print(f"{statistics.median(values):.3f}")' "$@"
}

# Compares two JSON reports as sets of groups: order inside a group and between groups is not part of
# the answer, because the old finder left both to Dictionary and sort order. Everything else is.
same_groups() {
    python3 - "$1" "$2" <<'PY'
import json, sys
def normalize(path):
    with open(path) as f:
        report = json.load(f)
    groups = []
    for group in report.get("groups", []):
        files = sorted((file["path"], file["modified"], file["sharesStorage"]) for file in group["files"])
        groups.append((group["size"], group["hash"], group["reclaimable"], files))
    return sorted(groups), report.get("reclaimable")
a, b = normalize(sys.argv[1]), normalize(sys.argv[2])
if a == b:
    print(f"{len(a[0])} groups, {a[1]} bytes reclaimable: identical")
    sys.exit(0)
print("groups differ:", file=sys.stderr)
print(f"  only in baseline: {sorted(set(a[0]) - set(b[0]))[:3]}", file=sys.stderr)
print(f"  only in current:  {sorted(set(b[0]) - set(a[0]))[:3]}", file=sys.stderr)
sys.exit(1)
PY
}

run_workload() {
    local workload="$1" dir="$2"
    local a_times=() b_times=() a_search=() b_search=() i
    local a_json="$FIXTURE/$workload.baseline.json" b_json="$FIXTURE/$workload.current.json"
    local args=("$dir" --json --min-size "$MIN_SIZE_MB" --top 100000)

    echo
    echo "== $workload ($(find "$dir" -type f | wc -l | tr -d ' ') files, $(du -sh "$dir" | cut -f1)) =="
    # Same warm-up for both: the first run pays for cold metadata and page cache.
    "$CURRENT" duplicates "${args[@]}" > /dev/null
    if [ -n "$BASELINE" ]; then
        "$BASELINE" duplicates "${args[@]}" > "$a_json"
        for ((i = 0; i < RUNS; i++)); do
            a_times+=("$(measure "$BASELINE" duplicates "${args[@]}")")
            b_times+=("$(measure "$CURRENT" duplicates "${args[@]}")")
        done
        "$CURRENT" duplicates "${args[@]}" > "$b_json"
        printf '  groups: '
        same_groups "$a_json" "$b_json"
        local a_median b_median
        a_median=$(median "${a_times[@]}")
        b_median=$(median "${b_times[@]}")
        echo "  baseline median ${a_median}s  runs: ${a_times[*]}"
        echo "  current  median ${b_median}s  runs: ${b_times[*]}"
        python3 -c "import sys; print(f'  speedup: {float(sys.argv[1]) / float(sys.argv[2]):.2f}x')" "$a_median" "$b_median"
        # Search-only seconds: both binaries print the time spent comparing content, after the scan.
        python3 - "$a_json" "$b_json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    before = json.load(f).get("seconds")
with open(sys.argv[2]) as f:
    after = json.load(f).get("seconds")
if before and after:
    print(f"  search only: {before}s before, {after}s after, {before / after:.2f}x")
else:
    print(f"  search only: before {before}, after {after}")
PY
    else
        for ((i = 0; i < RUNS; i++)); do
            b_times+=("$(measure "$CURRENT" duplicates "${args[@]}")")
        done
        "$CURRENT" duplicates "${args[@]}" > "$b_json"
        echo "  median $(median "${b_times[@]}")s  runs: ${b_times[*]}"
    fi
    rm -f "$a_json" "$b_json"
}

echo "fixture: $FIXTURE"
echo "current: $CURRENT"
[ -z "$BASELINE" ] || echo "baseline: $BASELINE"
echo "runs per binary: $RUNS, --min-size: $MIN_SIZE_MB MB"

case "$WORKLOAD" in
    lookalikes|mixed) run_workload "$WORKLOAD" "$FIXTURE/$WORKLOAD" ;;
    both)
        run_workload lookalikes "$FIXTURE/lookalikes"
        run_workload mixed "$FIXTURE/mixed"
        ;;
esac
