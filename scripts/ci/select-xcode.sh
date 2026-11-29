#!/bin/bash
# Selects the newest non-beta Xcode installed on the runner.
# Avoiding beta/RC builds prevents sudden compiler or SDK regressions when
# GitHub runner images preinstall upcoming Xcode betas.
set -euo pipefail

select_candidate() {
  local candidates=()
  local app base
  for app in /Applications/Xcode*.app; do
    [[ -d "$app" ]] || continue
    base="$(basename "$app")"
    if [[ "$1" == "stable" ]]; then
      case "$base" in
        *[Bb]eta*|*[Rr][Cc]*) continue ;;
      esac
    fi
    candidates+=("$app")
  done
  if (( ${#candidates[@]} == 0 )); then
    return 1
  fi
  printf '%s\n' "${candidates[@]}" | sort -V | tail -1
}

xcode="$(select_candidate stable || select_candidate any || true)"
if [[ -z "$xcode" ]]; then
  echo "error: no Xcode installation found under /Applications" >&2
  exit 1
fi

echo "Selected Xcode: $xcode"
sudo xcode-select -s "$xcode"
xcodebuild -version
swift --version
