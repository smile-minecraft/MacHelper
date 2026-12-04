#!/bin/bash
# Disk analysis benchmark: compiles scripts/perf/disk-scan-bench/main.swift twice at -O, once
# against a base commit's sources and once against the working tree, then interleaves the two
# builds on the same fixture tree (A B A B ...) and reports medians and the speed-up.
#
#   scripts/perf/disk-scan-bench.sh                       # HEAD (base) vs working tree
#   scripts/perf/disk-scan-bench.sh --base <commit>       # another base
#   scripts/perf/disk-scan-bench.sh --repeats 5           # independent A/B rounds
#   scripts/perf/disk-scan-bench.sh --phases scan.default,cache.load
#   scripts/perf/disk-scan-bench.sh --prepare             # only build the fixture tree
#
# Both builds compile the same DiskScan and Telemetry sources plus the same main.swift; only
# the DiskScan sources and the C bridge come from a different commit. The module is always
# named DiskScan, so the driver code is identical on both sides.
#
# The fixture tree lives in tmp/perf-tree (gitignored). Pass --tree to reuse it elsewhere.
# Nothing under it is opened by anything except this benchmark.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BASE="HEAD"
REPEATS=5
PHASES="scan.default,scan.keepAll,snapshot.capture,cache.save,cache.load,insights,largestFiles,filter,sunburst,treemap,family"
TREE="$ROOT/tmp/perf-tree"
OUT="$ROOT/tmp/perf-bench"
PREPARE_ONLY=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --base) BASE="$2"; shift 2 ;;
        --repeats) REPEATS="$2"; shift 2 ;;
        --phases) PHASES="$2"; shift 2 ;;
        --tree) TREE="$2"; shift 2 ;;
        --prepare) PREPARE_ONLY=1; shift ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "unknown argument: $1" >&2; exit 64 ;;
    esac
done

BASE_SHA="$(git -C "$ROOT" rev-parse --verify "$BASE^{commit}")"
mkdir -p "$OUT"
BASE_SRC="$OUT/base-src"

# Materialize the base commit's DiskScan, Telemetry and C bridge sources.
rm -rf "$BASE_SRC"
mkdir -p "$BASE_SRC"
git -C "$ROOT" archive "$BASE_SHA" Sources/DiskScan Sources/Telemetry Sources/CSystemBridge \
    | tar -x -C "$BASE_SRC"
# The driver itself is the working tree's copy, used unchanged for both builds.
cp "$ROOT/scripts/perf/disk-scan-bench/main.swift" "$BASE_SRC/main.swift"

build() {   # build <name> <source root>
    local name="$1" src="$2"
    local module_dir="$OUT/$name"
    rm -rf "$module_dir"
    mkdir -p "$module_dir/include" "$module_dir/lib"
    # SwiftPM generates this module map; with plain swiftc it has to be written out.
    cat > "$module_dir/include/module.modulemap" <<EOF
module CSystemBridge {
    header "$src/Sources/CSystemBridge/include/CSystemBridge.h"
    export *
}
EOF
    clang -O -c "$src/Sources/CSystemBridge/CSystemBridge.c" -I "$src/Sources/CSystemBridge/include" \
        -o "$module_dir/CSystemBridge.o"
    swiftc -O -emit-library -emit-module -module-name Telemetry \
        -swift-version 6 -target "$(uname -m)-apple-macosx14.0" \
        -emit-module-path "$module_dir/include/Telemetry.swiftmodule" \
        "$src"/Sources/Telemetry/*.swift \
        -o "$module_dir/lib/libTelemetry.dylib"
    swiftc -O -whole-module-optimization -module-name DiskScan \
        -swift-version 6 -target "$(uname -m)-apple-macosx14.0" \
        -I "$module_dir/include" -L "$module_dir/lib" -lTelemetry \
        -Xlinker -rpath -Xlinker "$module_dir/lib" \
        "$src"/Sources/DiskScan/ByteSizeFormat.swift \
        "$src"/Sources/DiskScan/ChartLayouts.swift \
        "$src"/Sources/DiskScan/DemoTree.swift \
        "$src"/Sources/DiskScan/DiskNode.swift \
        "$src"/Sources/DiskScan/DiskScanner.swift \
        "$src"/Sources/DiskScan/Duplicates.swift \
        "$src"/Sources/DiskScan/FileFilter.swift \
        "$src"/Sources/DiskScan/LocalSnapshots.swift \
        "$src"/Sources/DiskScan/MaterializeProtection.swift \
        "$src"/Sources/DiskScan/ScanCache.swift \
        "$src"/Sources/DiskScan/ScanProgressReadout.swift \
        "$src"/Sources/DiskScan/SpaceAccounting.swift \
        "$src"/Sources/DiskScan/SpaceInsights.swift \
        "$src"/main.swift \
        "$module_dir/CSystemBridge.o" \
        -o "$module_dir/bench" \
        -framework CoreServices -framework CoreGraphics -framework IOKit -lIOReport
}

echo "Building base ($BASE_SHA) ..." >&2
build base "$BASE_SRC"
# The working tree's DiskScan sources; its main.swift is staged the same way as the base's.
rm -rf "$OUT/candidate-src"
mkdir -p "$OUT/candidate-src"
git -C "$ROOT" ls-files -z Sources/DiskScan Sources/Telemetry Sources/CSystemBridge | tar --null -T - -c | tar -x -C "$OUT/candidate-src"
cp "$ROOT/scripts/perf/disk-scan-bench/main.swift" "$OUT/candidate-src/main.swift"
echo "Building candidate (working tree) ..." >&2
build candidate "$OUT/candidate-src"

if [ "$PREPARE_ONLY" = 1 ]; then
    MH_PERF_TREE="$TREE" MH_PERF_ONLY=prepare "$OUT/candidate/bench"
    echo "Fixture tree ready: $TREE"
    exit 0
fi

# Warm the tree so the first measured run is not the one that creates it.
MH_PERF_TREE="$TREE" MH_PERF_ONLY=prepare "$OUT/candidate/bench" >/dev/null
# Prime the file cache once per build; measurements then reflect the scanner, not cold reads.
MH_PERF_TREE="$TREE" MH_PERF_ONLY=scan.default MH_PERF_RUNS=1 "$OUT/base/bench" >/dev/null
MH_PERF_TREE="$TREE" MH_PERF_ONLY=scan.default MH_PERF_RUNS=1 "$OUT/candidate/bench" >/dev/null

RESULTS="$OUT/results.txt"
: > "$RESULTS"
for round in $(seq 1 "$REPEATS"); do
    for side in base candidate; do
        MH_PERF_TREE="$TREE" MH_PERF_ONLY="$PHASES" MH_PERF_RUNS=1 \
            "$OUT/$side/bench" | sed -n 's/^PERF \([^ ]*\) \([0-9.]*\)$/'"$side"' \1 \2/p' >> "$RESULTS"
        echo "round $round/$REPEATS $side done" >&2
    done
done

echo
echo "phase                            base ms   candidate ms   speed-up"
echo "------------------------------------------------------------------"
for phase in ${PHASES//,/ }; do
    python3 - "$RESULTS" "$phase" <<'PY'
import statistics, sys
path, phase = sys.argv[1], sys.argv[2]
base, cand = [], []
for line in open(path):
    side, name, value = line.split()
    if name != phase:
        continue
    (base if side == "base" else cand).append(float(value))
if not base or not cand:
    print(f"{phase:30s} {'-':>9s} {'-':>14s} {'-':>10s}")
else:
    b, c = statistics.median(base), statistics.median(cand)
    speed = f"{b / c:.2f}x" if c > 0 else "-"
    print(f"{phase:30s} {b:9.2f} {c:14.2f} {speed:>10s}   base={len(base)} cand={len(cand)}")
PY
done
echo
echo "Raw samples: $RESULTS"
