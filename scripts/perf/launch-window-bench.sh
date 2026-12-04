#!/bin/bash
# Time MacHelper from process start to the main window, using a mode that does not start
# Sparkle, the Helper, fans, tweaks or the status item and does not pass -AppleLanguages.
#
#   scripts/perf/launch-window-bench.sh --app PATH --out FILE [--runs N] [--mode launch-timing|measure-pages]
#
# PATH is the executable inside MacHelper.app (Contents/MacOS/MacHelper) or the .app bundle.
# `launch-timing` is the short probe. `measure-pages` is the older probe; its launchToWindowMs
# is read back from the file it writes. Both quit on their own.
set -euo pipefail

app=""
out=""
runs=5
mode="launch-timing"

usage() {
  echo "usage: $0 --app PATH --out FILE [--runs N] [--mode launch-timing|measure-pages]" >&2
  exit 64
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --app) app="${2:-}"; shift 2 ;;
    --out) out="${2:-}"; shift 2 ;;
    --runs) runs="${2:-}"; shift 2 ;;
    --mode) mode="${2:-}"; shift 2 ;;
    *) usage ;;
  esac
done

[ -n "$app" ] && [ -n "$out" ] || usage
if [ -d "$app" ]; then
  app="$app/Contents/MacOS/MacHelper"
fi
[ -x "$app" ] || { echo "not an executable: $app" >&2; exit 66; }
case "$mode" in
  launch-timing|measure-pages) ;;
  *) usage ;;
esac

mkdir -p "$(dirname "$out")"
work="$(mktemp -d "${TMPDIR:-/tmp}/machelper-launch-bench.XXXXXX")"
trap 'rm -rf "$work"' EXIT
: > "$out"

for ((run = 1; run <= runs; run++)); do
  report="$work/run-$run.json"
  rm -f "$report"
  set +e
  "$app" "--$mode" "$report" >/dev/null 2>&1
  exit_code=$?
  set -e
  seconds="null"
  if [ -f "$report" ]; then
    seconds=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("launchToWindowMs", "null"))' "$report" || echo null)
  fi
  printf '{"mode":"%s","run":%s,"launchToWindowMs":%s,"exit":%s}\n' \
    "$mode" "$run" "${seconds:-null}" "$exit_code" >> "$out"
  printf '%s run %s  launchToWindowMs=%s  exit %s\n' "$mode" "$run" "$seconds" "$exit_code"
done
