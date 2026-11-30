# Sourced (not run) from the repository root, after scripts/lib/env.sh, by the scripts that run
# the app's MacHelperTests bundle. Sets:
#   APP_TEST_DERIVED_DATA  where xcodebuild builds the app and its tests
#   APP_TEST_PRODUCTS      where the built products go when that is not under the derived data,
#                          otherwise empty
#   APP_TEST_FLAGS         the xcodebuild arguments shared by every app test run
# and defines prepare_app_test_products, which callers run before xcodebuild.
#
# The app tests run in a copy of MacHelper.app that LaunchServices starts on its own. When that
# copy sits on an external volume, macOS asks for permission before it may read the frameworks
# next to it, and the test host waits for that answer until xcodebuild gives up. So a checkout
# that is not on the startup disk puts the build products, and only those, in a folder there.
# Everything else stays in the checkout's build/.
# MACHELPER_TEST_DERIVED_DATA moves the whole build, products included, to the folder it names.

APP_TEST_PRODUCTS_ROOT="$HOME/Library/Developer/MacHelper/TestProducts"
APP_TEST_PRODUCTS=""
if [ -n "${MACHELPER_TEST_DERIVED_DATA:-}" ]; then
    APP_TEST_DERIVED_DATA="$MACHELPER_TEST_DERIVED_DATA"
else
    APP_TEST_DERIVED_DATA="build"
    if [ "$(stat -f %d "$PWD")" != "$(stat -f %d "$HOME")" ]; then
        APP_TEST_PRODUCTS="$APP_TEST_PRODUCTS_ROOT/$(printf '%s' "$PWD" | shasum | cut -c1-12)"
    fi
fi

APP_TEST_FLAGS=(
    -project MacHelper.xcodeproj -scheme MacHelper
    -destination "platform=macOS,arch=$(uname -m)"
    -derivedDataPath "$APP_TEST_DERIVED_DATA"
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=
)
if [ -n "$APP_TEST_PRODUCTS" ]; then
    APP_TEST_FLAGS+=(SYMROOT="$APP_TEST_PRODUCTS")
fi
if [ -n "${MACHELPER_SOURCE_PACKAGES_DIR:-}" ]; then
    APP_TEST_FLAGS+=(-clonedSourcePackagesDirPath "$MACHELPER_SOURCE_PACKAGES_DIR")
fi
if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    APP_TEST_FLAGS+=(COMPILER_INDEX_STORE_ENABLE=NO)
fi

# Each products folder names its checkout in a `checkout` file. This removes the folders whose
# checkout is gone (a deleted worktree, or a volume that is not mounted: the next run rebuilds),
# then records this checkout. A folder without a complete absolute path in that file, and a
# symbolic link, are left alone.
prepare_app_test_products() {
    local folder checkout
    for folder in "$APP_TEST_PRODUCTS_ROOT"/*; do
        [ -d "$folder" ] && [ ! -L "$folder" ] && [ -f "$folder/checkout" ] || continue
        # `read` fails on a line without its newline, so a half-written file never counts.
        IFS= read -r checkout < "$folder/checkout" || continue
        case "$checkout" in
            /*) [ -d "$checkout" ] || rm -rf "$folder" ;;
        esac
    done
    [ -n "$APP_TEST_PRODUCTS" ] || return 0
    mkdir -p "$APP_TEST_PRODUCTS" || return 1
    # Renamed into place, so a run in another checkout never reads a partial path.
    printf '%s\n' "$PWD" > "$APP_TEST_PRODUCTS/checkout.$$" &&
        mv -f "$APP_TEST_PRODUCTS/checkout.$$" "$APP_TEST_PRODUCTS/checkout"
}
