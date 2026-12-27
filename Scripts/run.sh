#!/usr/bin/env bash
# Scripts/run.sh — build, sign, and launch a debug Sator.app for daily development.
#
# Why this exists:
#   A bare `swift build` binary has no bundle, so there is no Info.plist for
#   the Local Network usage string, and its ad-hoc signature changes on every
#   build. macOS ties the Local Network permission to the code signature, so
#   each rebuild would ask again. Assembling .build/Sator.app and signing it
#   with a constant Apple Development identity keeps the grant across rebuilds.
#
# Usage:
#   Scripts/run.sh                    # build, assemble, sign, relaunch
#   Scripts/run.sh -- --some-flag     # pass arguments through to the app
#
#   DEV_SIGN_IDENTITY="Apple Development: You (TEAMID)" Scripts/run.sh
#
# Identity resolution: $DEV_SIGN_IDENTITY if set, else the first
# "Apple Development" identity in the keychain, else ad-hoc (the Local
# Network prompt will then reappear after every rebuild).

set -euo pipefail

APP_ARGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --) shift; APP_ARGS=("$@"); break ;;
        -h|--help) sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) printf 'run.sh: unknown argument: %s (app arguments go after --)\n' "$1" >&2; exit 2 ;;
    esac
done

# Dev values; the release scripts derive these from git tags instead.
export VERSION="${VERSION:-0.0.0}"
export CONFIG=debug
export DRY_RUN=0
# Never from .env.release: with the key, a debug build would update itself to the latest release.
export SPARKLE_PUBLIC_ED_KEY=""
_RUN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export APP_BUNDLE="$(cd "$_RUN_DIR/.." && pwd)/.build/Sator.app"

# shellcheck source=./release/_env.sh
. "$_RUN_DIR/release/_env.sh"

# ----- Build ----------------------------------------------------------------

if [ ! -d "$REPO_ROOT/Vendor/CIDevice.xcframework" ]; then
    log "Vendor/CIDevice.xcframework missing; running Scripts/build-idevice.sh..."
    "$SCRIPTS_DIR/build-idevice.sh"
fi

log "swift build (debug)..."
swift build --package-path "$REPO_ROOT" -c debug --product "$APP_NAME"
swift build --package-path "$REPO_ROOT" -c debug --product sator-mcp

# ----- Assemble -------------------------------------------------------------

"$RELEASE_SCRIPTS_DIR/assemble-app.sh"

# ----- Sign -----------------------------------------------------------------

IDENTITY="${DEV_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)"
fi
if [ -z "$IDENTITY" ]; then
    warn "no Apple Development identity found; signing ad-hoc. macOS will re-ask for Local Network access after every rebuild."
    IDENTITY="-"
fi

_dev_sign() { codesign --force --sign "$IDENTITY" "$@"; }

log "Signing $(basename "$APP_BUNDLE") with: $IDENTITY"
# Inside-out: the MCP helper and Sparkle's loose Autoupdate helper, nested bundles deepest first, then the app.
_dev_sign "$APP_BUNDLE/Contents/MacOS/sator-mcp"
while IFS= read -r -d '' BIN; do
    _dev_sign "$BIN"
done < <(find "$APP_BUNDLE/Contents/Frameworks" -type f -name Autoupdate -print0)
while IFS= read -r -d '' CODE_BUNDLE; do
    _dev_sign "$CODE_BUNDLE"
done < <(find "$APP_BUNDLE/Contents/Frameworks" -depth -type d \
    \( -name '*.xpc' -o -name '*.app' -o -name '*.framework' \) -print0)
_dev_sign "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE" || die "codesign --verify failed"

# ----- Relaunch -------------------------------------------------------------

# Stop only the debug bundle's own process; an installed /Applications/Sator.app
# has the same process name and must be left alone.
DEBUG_BIN="$APP_BUNDLE/Contents/MacOS/$APP_NAME"
_debug_pids() {
    local pid
    for pid in $(pgrep -x "$APP_NAME" 2>/dev/null || true); do
        [ "$(ps -o comm= -p "$pid" 2>/dev/null || true)" = "$DEBUG_BIN" ] && printf '%s\n' "$pid"
    done
    return 0
}
_pids="$(_debug_pids)"
if [ -n "$_pids" ]; then
    log "Quitting running debug $APP_NAME..."
    # shellcheck disable=SC2086
    kill $_pids 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        [ -z "$(_debug_pids)" ] && break
        sleep 0.5
    done
    if [ -n "$(_debug_pids)" ]; then
        die "debug $APP_NAME did not quit after SIGTERM; quit it manually and re-run."
    fi
fi

log "Launching $APP_BUNDLE"
if [ "${#APP_ARGS[@]}" -gt 0 ]; then
    open "$APP_BUNDLE" --args "${APP_ARGS[@]}"
else
    open "$APP_BUNDLE"
fi
