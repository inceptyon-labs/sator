#!/usr/bin/env bash
# sign.sh - strip and codesign the app bundle inside-out.
#
# Signing order (mandatory; Apple rejects "signed app wrapping unsigned
# helper" at notarization time):
#
#   0. Strip the shipped Mach-O executable before anything is signed.
#   1. Loose Mach-O helpers: sator-mcp beside the app's executable, and Sparkle's
#      Autoupdate inside its framework.
#   2. Every valid nested *.xpc, *.app, *.framework, and *.bundle, deepest
#      first. SwiftPM resource bundles are plain directories sealed by the
#      top-level app signature, not signable code bundles.
#   3. The top-level Sator.app, with entitlements and hardened runtime.
#
# After signing, asserts the Authority line starts with
# "Developer ID Application" and that `codesign --verify --deep --strict`
# returns clean. These are the two checks Gatekeeper will run on a fresh
# machine; failing here locally is cheaper than finding out at notarize time.

set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./_env.sh
. "$_SCRIPT_DIR/_env.sh"

[ -n "${SIGNING_IDENTITY:-}" ] || die "SIGNING_IDENTITY not set; see .env.release.example"

ENTITLEMENTS="$APPSHELL_DIR/Sator.entitlements"
[ -f "$ENTITLEMENTS" ] || die "missing entitlements at $ENTITLEMENTS"

if [ "${DRY_RUN:-0}" != "1" ] && [ ! -d "$APP_BUNDLE" ]; then
    die "no app to sign at $APP_BUNDLE (did assemble-app.sh run?)"
fi

# Verify identity is present in the keychain (skipped under dry-run so the
# smoke flow works on a machine without a real Developer ID cert).
if [ "${DRY_RUN:-0}" != "1" ]; then
    # security find-identity prints each identity wrapped in double-quotes;
    # anchor the match on the quotes to avoid accepting a substring of a
    # different identity.
    if ! security find-identity -v -p codesigning | grep -qF "\"$SIGNING_IDENTITY\"" \
        && ! security find-identity -v -p codesigning | grep -qF "$SIGNING_IDENTITY"; then
        die "signing identity not found in keychain: $SIGNING_IDENTITY

Run: security find-identity -v -p codesigning
to see the available identities, and set SIGNING_IDENTITY to either the
SHA-1 hash or exact 'Developer ID Application: ...' string."
    fi
fi

_sign() {
    run codesign \
        --force \
        --timestamp \
        --options runtime \
        "$@"
}

"$RELEASE_SCRIPTS_DIR/strip-binaries.sh"

# ----- Phase 1: loose Mach-O helpers inside frameworks --------------------
# Sparkle.framework ships a loose Autoupdate helper at
# Versions/<v>/Autoupdate that codesign does NOT sign when the framework
# bundle itself is signed. Notarization rejects it as "not signed with a
# valid Developer ID certificate" + "signature does not include a secure
# timestamp". Sign it explicitly before the framework is sealed below.
log "Phase 1/3: signing loose Mach-O helpers..."
loose_count=0
while IFS= read -r -d '' BIN; do
    [ -f "$BIN" ] || continue
    log "  $BIN"
    _sign --sign "$SIGNING_IDENTITY" "$BIN"
    loose_count=$((loose_count + 1))
done < <(
    find "$APP_BUNDLE/Contents/Frameworks" -type f -name Autoupdate -print0 2>/dev/null || true
)
# sator-mcp sits beside the app's executable in Contents/MacOS, where the app's own
# signature doesn't cover it either.
log "  $APP_BUNDLE/Contents/MacOS/sator-mcp"
_sign --sign "$SIGNING_IDENTITY" "$APP_BUNDLE/Contents/MacOS/sator-mcp"
loose_count=$((loose_count + 1))
log "  signed $loose_count loose helpers"

# ----- Phase 2: nested bundles (deepest-first via -depth) -------------------
log "Phase 2/3: signing nested code bundles (deepest first)..."
nested_count=0
while IFS= read -r -d '' CODE_BUNDLE; do
    case "$CODE_BUNDLE" in
        *.bundle)
            if [ ! -f "$CODE_BUNDLE/Contents/Info.plist" ] \
                && [ ! -f "$CODE_BUNDLE/Info.plist" ] \
                && [ ! -f "$CODE_BUNDLE/Resources/Info.plist" ]; then
                log "  skipping plain resource bundle: $CODE_BUNDLE"
                continue
            fi
            ;;
    esac
    log "  $CODE_BUNDLE"
    _sign --sign "$SIGNING_IDENTITY" "$CODE_BUNDLE"
    nested_count=$((nested_count + 1))
done < <(
    find "$APP_BUNDLE/Contents" -depth -type d \
        \( -name '*.xpc' -o -name '*.app' -o -name '*.framework' -o -name '*.bundle' \) \
        -print0 2>/dev/null || true
)
log "  signed $nested_count nested bundles"

# ----- Phase 3: top-level .app with entitlements ----------------------------
log "Phase 3/3: signing $APP_BUNDLE with entitlements..."
_sign \
    --entitlements "$ENTITLEMENTS" \
    --sign "$SIGNING_IDENTITY" \
    "$APP_BUNDLE"

# ----- Post-sign assertions -------------------------------------------------
if [ "${DRY_RUN:-0}" != "1" ]; then
    CODESIGN_DETAILS="$(codesign -dv --verbose=2 "$APP_BUNDLE" 2>&1)"
    AUTHORITY="$(printf '%s\n' "$CODESIGN_DETAILS" \
        | sed -n 's/^Authority=//p' \
        | head -1)"

    case "$AUTHORITY" in
        "Developer ID Application:"*)
            log "Signed with: $AUTHORITY"
            ;;
        "")
            die "codesign produced no Authority line; app is not signed"
            ;;
        *)
            die "unexpected signing authority: '$AUTHORITY' (expected 'Developer ID Application: ...')"
            ;;
    esac

    log "Verifying signature chain..."
    codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE" \
        || die "codesign --verify failed; see output above"
fi

log "Signing complete."
