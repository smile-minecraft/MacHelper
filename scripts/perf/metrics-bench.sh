#!/bin/bash
# Per-round cost of the Metrics samplers, for comparing two checkouts on one machine.
#
#   scripts/perf/metrics-bench.sh [rounds] [--only name1,name2]
#
# Prints one BENCH line per sampler with the median and mean wall time, CPU time and
# allocation count of one sample() call. Interleave two checkouts (A B A B) and compare the
# medians; a single run of a shared machine is not enough to tell noise from a change.
#
# Set METRICS_BENCH_SWIFT_FLAGS to build with different flags (default: -c release, which is
# what the app ships), and METRICS_BENCH_BIN to measure an already built mhprobe instead of
# building one.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
rounds=${1:-20}
shift || true

work="$root/tmp/metrics-bench"
mkdir -p "$work"

probe="$work/metrics-alloc-probe.dylib"
if [ ! -f "$probe" ] || [ "$root/scripts/perf/metrics-alloc-probe.c" -nt "$probe" ]; then
    clang -dynamiclib -O2 -o "$probe" "$root/scripts/perf/metrics-alloc-probe.c"
fi

if [ -n "${METRICS_BENCH_BIN:-}" ]; then
    binary=$METRICS_BENCH_BIN
else
    # shellcheck disable=SC2086
    swift build ${METRICS_BENCH_SWIFT_FLAGS:--c release} --product mhprobe >/dev/null
    binary=$root/.build/release/mhprobe
fi

DYLD_INSERT_LIBRARIES="$probe" "$binary" bench --rounds "$rounds" "$@"
