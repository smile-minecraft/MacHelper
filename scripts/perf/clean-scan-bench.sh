#!/bin/zsh
# Alternating A/B benchmark for the cleaning and project-artifact scans.
#
#   scripts/perf/clean-scan-bench.sh
#
# CLEAN_SCAN_RUNS      number of alternating pairs (default 7, at least 5 is meaningful)
# CLEAN_SCAN_BASE_REF  revision to compare against (default: merge base with origin/main)
#
# Both builds scan exactly the same generated fake home under the worktree's tmp/ folder. The
# fixture, the two Swift builds and the raw output stay local; nothing touches the real home folder.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"

runs=${CLEAN_SCAN_RUNS:-7}
fixture="$root/tmp/clean-scan-bench-home"
results="$root/tmp/clean-scan-bench-results"
baseline="$root/tmp/clean-scan-baseline"
base_ref=${CLEAN_SCAN_BASE_REF:-$(git merge-base HEAD origin/main 2>/dev/null || git rev-parse HEAD~1)}

mkdir -p "$root/tmp" "$results"
if [[ -e "$baseline" ]]; then
  echo "Removing stale baseline worktree at $baseline" >&2
  git worktree remove --force "$baseline"
fi
git worktree add --detach "$baseline" "$base_ref" >/dev/null
cleanup() { git worktree remove --force "$baseline" >/dev/null 2>&1 || true; }
trap cleanup EXIT

cp "$root/Tests/CleanEngineTests/CleanScanPerfBenchmark.swift" \
   "$baseline/Tests/CleanEngineTests/CleanScanPerfBenchmark.swift"

export CLEAN_SCAN_BENCH=1 CLEAN_SCAN_BENCH_HOME="$fixture"

run() {  # <build directory> <label> <iteration>
  local dir=$1 label=$2 iteration=$3
  (cd "$dir" && swift test -c release --filter CleanScanPerfBenchmark 2>/dev/null) \
    | grep '^BENCH name=' > "$results/$label-$iteration.txt"
}

echo "base=$base_ref runs=$runs fixture=$fixture"
# Build both and generate the fixture before timing anything.
run "$baseline" warmup 0
run "$root" warmup 0

for i in $(seq 1 "$runs"); do
  if (( i % 2 == 1 )); then
    run "$baseline" before "$i"
    run "$root" after "$i"
  else
    run "$root" after "$i"
    run "$baseline" before "$i"
  fi
  echo "pair $i done"
done

python3 - "$results" "$runs" <<'PY'
import pathlib, re, statistics, sys
folder, runs = pathlib.Path(sys.argv[1]), int(sys.argv[2])
patterns = ("clean-scan", "clean-artifacts", "phase-safety", "phase-measure-dirs")

def read(label):
    samples = {p: [] for p in patterns}
    for i in range(1, runs + 1):
        file = folder / f"{label}-{i}.txt"
        if not file.exists():
            continue
        values = {}
        for line in file.read_text().splitlines():
            m = re.match(r"BENCH name=(\S+) ms=([\d.]+)", line)
            if m and m.group(1) in samples:
                values[m.group(1)] = float(m.group(2))
        for p in patterns:
            if p in values:
                samples[p].append(values[p])
    return samples

before, after = read("before"), read("after")
print("\nmetric                 before ms   after ms   median of pair ratios   pairs")
for p in patterns:
    a, b = before[p], after[p]
    if not a or not b:
        continue
    ratios = sorted(x / y for x, y in zip(a, b) if y > 0)
    paired = statistics.median(ratios)
    ma, mb = statistics.median(a), statistics.median(b)
    print(f"{p:22} {ma:10.3f} {mb:10.3f} {paired:9.2f}x               {len(a):5d}")
print("\nRaw samples are in", folder)
PY
