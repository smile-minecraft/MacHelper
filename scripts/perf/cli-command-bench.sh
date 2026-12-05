#!/bin/bash
# Time the machelper commands on the launch and report path.
#
#   scripts/perf/cli-command-bench.sh --binary PATH --label NAME --out FILE [--runs N]
#
# PATH is the machelper executable. Each run is one process. Nothing is deleted: `clean` is the
# preview (no --yes), and `updates` reads the catalog already on disk. This script does not pass
# -AppleLanguages or write preferences. A command that is still running after --cap seconds is
# stopped and recorded as a timeout.
#
# Output is one JSON object per run: {"label","command","run","seconds","exit","timedOut"}.
set -euo pipefail

binary=""
label="candidate"
out=""
runs=5
cap=45
only=""

usage() {
  echo "usage: $0 --binary PATH --out FILE [--label NAME] [--runs N] [--cap SECONDS] [--only NAME]" >&2
  exit 64
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --binary) binary="${2:-}"; shift 2 ;;
    --label) label="${2:-}"; shift 2 ;;
    --out) out="${2:-}"; shift 2 ;;
    --runs) runs="${2:-}"; shift 2 ;;
    --cap) cap="${2:-}"; shift 2 ;;
    --only) only="${2:-}"; shift 2 ;;
    *) usage ;;
  esac
done

[ -n "$binary" ] && [ -x "$binary" ] || usage
[ -n "$out" ] || usage
mkdir -p "$(dirname "$out")"

# name, then the arguments. `clean` stays a preview. `doctor` is the health report.
commands=(
  "tweaks list|tweaks|list"
  "status|status"
  "security|security"
  "startup|startup"
  "doctor|doctor"
  "report|report|--sections|health,security,updates|--format|text"
  "cable|cable"
  "windows list|windows|list"
  "clean preview|clean"
  "updates|updates"
)

json_escape() {
  python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"
}

: > "$out"
for spec in "${commands[@]}"; do
  IFS='|' read -r -a parts <<< "$spec"
  name="${parts[0]}"
  args=("${parts[@]:1}")
  if [ -n "$only" ] && [ "$only" != "$name" ]; then
    continue
  fi
  for ((run = 1; run <= runs; run++)); do
    start=$(python3 -c 'import time; print(f"{time.perf_counter():.6f}")')
    set +e
    # alarm is cleared by exec, so the limit has to live in the parent and kill the child.
    perl -e '
      my $cap = shift @ARGV;
      my $pid = fork();
      die "fork: $!" unless defined $pid;
      if ($pid == 0) { exec @ARGV or die "exec: $!"; }
      local $SIG{ALRM} = sub { kill "TERM", $pid; sleep 1; kill "KILL", $pid; exit 142; };
      alarm $cap;
      waitpid($pid, 0);
      my $status = $?;
      if ($status & 127) { exit 128 + ($status & 127); }
      exit($status >> 8);
    ' "$cap" "$binary" "${args[@]}" >/dev/null 2>&1
    exit_code=$?
    set -e
    end=$(python3 -c 'import time; print(f"{time.perf_counter():.6f}")')
    seconds=$(python3 -c 'import sys; print(f"{float(sys.argv[2]) - float(sys.argv[1]):.4f}")' "$start" "$end")
    timed_out=false
    # perl's alarm exits 142 (128+SIGALRM) when the command is still running.
    if [ "$exit_code" -eq 142 ]; then
      timed_out=true
    fi
    label_json=$(json_escape "$label")
    name_json=$(json_escape "$name")
    printf '{"label":%s,"command":%s,"run":%s,"seconds":%s,"exit":%s,"timedOut":%s}\n' \
      "$label_json" "$name_json" "$run" "$seconds" "$exit_code" "$timed_out" >> "$out"
    printf '%s  %-16s run %s  %ss  exit %s\n' "$label" "$name" "$run" "$seconds" "$exit_code"
  done
done
