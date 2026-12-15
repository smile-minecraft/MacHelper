#!/bin/bash
# Downloads the pinned XcodeGen release artifact bundle into build/Vendor/XcodeGen.
# Used by CI instead of `brew install xcodegen` so builds are faster, deterministic,
# and immune to Homebrew update hiccups.
set -euo pipefail
cd "$(dirname "$0")/../.."

VERSION="2.49.0"
URL="https://github.com/yonaskolb/XcodeGen/releases/download/${VERSION}/xcodegen.artifactbundle.zip"
SHA256="06e03a845e559e433f7f74e44c95f40e098ce0a0b9eb55a46fccabd83ed0db18"
DEST="build/Vendor/XcodeGen"
BIN_DIR="${DEST}/xcodegen.artifactbundle/xcodegen-${VERSION}-macosx/bin"
ZIP="build/Vendor/xcodegen-${VERSION}.zip"

if [[ "${1:-}" == "--print-bin" ]]; then
  echo "$PWD/${BIN_DIR}"
  exit 0
fi

if [[ -x "${BIN_DIR}/xcodegen" ]]; then
  echo "XcodeGen ${VERSION} already present: ${BIN_DIR}/xcodegen"
  exit 0
fi

mkdir -p build/Vendor
echo "→ Downloading XcodeGen ${VERSION}"
curl -fL --retry 3 --connect-timeout 15 -o "$ZIP" "$URL"
echo "${SHA256}  ${ZIP}" | shasum -a 256 -c -
case "$DEST" in
  build/Vendor/XcodeGen) rm -rf "$DEST" ;;
  *) echo "✗ refusing to clean unexpected path: ${DEST}" >&2; exit 1 ;;
esac
mkdir -p "$DEST"
ditto -x -k "$ZIP" "$DEST"
[[ -x "${BIN_DIR}/xcodegen" ]] || { echo "✗ xcodegen binary missing after extraction" >&2; exit 1; }
rm -f "$ZIP"
echo "XcodeGen ${VERSION} ready: ${BIN_DIR}/xcodegen"
