#!/bin/bash
#
# Checks scripts/lib/app-tests.sh: where the app tests build, where their products go, and which
# leftover product folders it removes. Builds nothing.
#
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
LIB="$ROOT/scripts/lib/app-tests.sh"
TMP=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/machelper-products.XXXXXX")" && pwd -P)
trap 'rm -rf "$TMP"' EXIT

# A space in the home folder catches unquoted paths.
FAKE_HOME="$TMP/a home"
PRODUCTS_ROOT="$FAKE_HOME/Library/Developer/MacHelper/TestProducts"
STARTUP_CHECKOUT="$TMP/checkout"
mkdir -p "$FAKE_HOME" "$STARTUP_CHECKOUT"
# /dev is always its own file system, so it stands in for a checkout on another volume.
OTHER_CHECKOUT=/dev

failures=0
check() { # <description> <expected> <actual>
    if [ "$2" != "$3" ]; then
        echo "FAIL: $1"
        echo "  expected: $2"
        echo "  actual:   $3"
        failures=$((failures + 1))
    fi
}

# Sources the library from <directory> and runs <commands> there, with <override> as
# MACHELPER_TEST_DERIVED_DATA.
in_checkout() { # <directory> <override> <commands>
    (cd "$1" && HOME="$FAKE_HOME" MACHELPER_TEST_DERIVED_DATA="$2" \
        bash -c 'set -uo pipefail; . "$1"; eval "$2"' _ "$LIB" "$3")
}

symroot='for flag in "${APP_TEST_FLAGS[@]}"; do case "$flag" in SYMROOT=*) printf "%s" "${flag#SYMROOT=}" ;; esac; done'
hash_of() { printf '%s' "$1" | shasum | cut -c1-12; }

# MARK: - Where things go

check "startup disk: derived data" "build" \
    "$(in_checkout "$STARTUP_CHECKOUT" "" 'printf "%s" "$APP_TEST_DERIVED_DATA"')"
check "startup disk: products stay in the derived data" "" \
    "$(in_checkout "$STARTUP_CHECKOUT" "" "$symroot")"

check "other volume: derived data stays in the checkout" "build" \
    "$(in_checkout "$OTHER_CHECKOUT" "" 'printf "%s" "$APP_TEST_DERIVED_DATA"')"
check "other volume: products go to the startup disk" "$PRODUCTS_ROOT/$(hash_of /dev)" \
    "$(in_checkout "$OTHER_CHECKOUT" "" "$symroot")"

check "override: derived data" "$TMP/elsewhere" \
    "$(in_checkout "$OTHER_CHECKOUT" "$TMP/elsewhere" 'printf "%s" "$APP_TEST_DERIVED_DATA"')"
check "override: products stay in the derived data" "" \
    "$(in_checkout "$OTHER_CHECKOUT" "$TMP/elsewhere" "$symroot")"

# MARK: - Leftovers

make_folder() { # <name> <marker contents, passed to printf as the format>
    mkdir -p "$PRODUCTS_ROOT/$1/Debug"
    # shellcheck disable=SC2059
    printf "$2" > "$PRODUCTS_ROOT/$1/checkout"
}
state() { [ -e "$PRODUCTS_ROOT/$1" ] && echo kept || echo removed; }

reset_leftovers() {
    rm -rf "$PRODUCTS_ROOT" "$TMP/linked"
    make_folder gone "$TMP/deleted checkout\n"
    make_folder alive "$STARTUP_CHECKOUT\n"
    make_folder half-written "$TMP/deleted"
    make_folder relative "some/relative/path\n"
    make_folder empty "\n"
    mkdir -p "$PRODUCTS_ROOT/unmarked" "$TMP/linked"
    printf '%s\n' "$TMP/deleted checkout" > "$TMP/linked/checkout"
    ln -s "$TMP/linked" "$PRODUCTS_ROOT/link"
}

for from in "$STARTUP_CHECKOUT" "$OTHER_CHECKOUT"; do
    reset_leftovers
    in_checkout "$from" "" prepare_app_test_products
    check "from $from: prepare succeeds" 0 "$?"
    check "from $from: a deleted checkout's products" removed "$(state gone)"
    check "from $from: an existing checkout's products" kept "$(state alive)"
    check "from $from: a half-written marker" kept "$(state half-written)"
    check "from $from: a relative path in the marker" kept "$(state relative)"
    check "from $from: an empty marker" kept "$(state empty)"
    check "from $from: a folder without a marker" kept "$(state unmarked)"
    check "from $from: a symbolic link" kept "$(state link)"
    check "from $from: the link's target" yes "$([ -f "$TMP/linked/checkout" ] && echo yes || echo no)"
done

rm -rf "$PRODUCTS_ROOT"
in_checkout "$STARTUP_CHECKOUT" "" prepare_app_test_products
check "startup disk: creates no products folder" no "$([ -e "$PRODUCTS_ROOT" ] && echo yes || echo no)"

in_checkout "$OTHER_CHECKOUT" "" prepare_app_test_products
in_checkout "$OTHER_CHECKOUT" "" prepare_app_test_products
check "other volume: records its checkout, also on a second run" /dev \
    "$(cat "$PRODUCTS_ROOT/$(hash_of /dev)/checkout" 2>/dev/null)"

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "app test product checks passed"
