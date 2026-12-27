#!/usr/bin/env bash
# appcast.sh — stage the release DMG and ask Sparkle to generate/sign appcast XML.
#
# The generated folder is ready to upload to the HTTPS directory that hosts
# SPARKLE_FEED_URL. Sparkle's generate_appcast reads SUFeedURL/SUPublicEDKey
# from the built app inside the DMG and signs archives, appcast XML, and
# markdown release notes using the EdDSA private key in Keychain.

set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./_env.sh
. "$_SCRIPT_DIR/_env.sh"

UPDATES_DIR="$SPARKLE_UPDATES_DIR"
# generate_appcast pairs release notes to an archive by the archive's base name
# with the extension swapped (Sator-X.Y.Z.dmg -> Sator-X.Y.Z.{md,html}).
# Naming these "<dmg>.md" instead leaves the appcast item with no <description>,
# which makes Sparkle's release-notes pane spin forever on the update prompt.
RELEASE_NOTES_MARKDOWN_PATH="$RELEASE_NOTES_MD_PATH"

GENERATE_APPCAST="$(find_sparkle_tool generate_appcast)"
if [ -z "$GENERATE_APPCAST" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        warn "Sparkle generate_appcast not found (dry-run: continuing)."
        GENERATE_APPCAST="generate_appcast"
    else
        die "Sparkle generate_appcast not found. Run 'swift package resolve' so SPM fetches Sparkle artifacts."
    fi
fi

if [ "${DRY_RUN:-0}" != "1" ] && [ ! -f "$DMG_PATH" ]; then
    die "no DMG to publish at $DMG_PATH"
fi

log "Staging Sparkle appcast inputs in $UPDATES_DIR..."
run mkdir -p "$UPDATES_DIR"
run cp "$DMG_PATH" "$UPDATES_DIR/"

if [ "${DRY_RUN:-0}" != "1" ]; then
    # No heading: GitHub and Sparkle both show the version above the notes.
    changelog_section "$VERSION" > "$RELEASE_NOTES_MARKDOWN_PATH" \
        || warn "CHANGELOG.md has no notes for $VERSION."

    if command -v cmark >/dev/null 2>&1; then
        cmark "$RELEASE_NOTES_MARKDOWN_PATH" > "$RELEASE_NOTES_HTML_PATH"
    elif command -v pandoc >/dev/null 2>&1; then
        pandoc "$RELEASE_NOTES_MARKDOWN_PATH" -f markdown -t html -o "$RELEASE_NOTES_HTML_PATH"
    else
        warn "cmark/pandoc not found; Sparkle 2.9 will render markdown release notes directly."
    fi
else
    log "DRY-RUN: write release notes to $RELEASE_NOTES_MARKDOWN_PATH"
    log "DRY-RUN: render markdown release notes to $RELEASE_NOTES_HTML_PATH when cmark/pandoc is available"
fi

# The feed itself stays on releases/latest/download, but Sparkle derives the
# enclosure and release-notes URLs from the feed URL unless told otherwise, and
# those "latest" URLs 404 once a newer release exists. Pin both to this tag's
# release assets. SPARKLE_DOWNLOAD_URL_PREFIX overrides the default.
# SPARKLE_ED_KEY_FILE passes the EdDSA private key explicitly instead of
# reading it from Keychain; SPARKLE_KEY_ACCOUNT picks a Keychain account.
URL_PREFIX="${SPARKLE_DOWNLOAD_URL_PREFIX:-$DOWNLOAD_URL_PREFIX}"
GENERATE_APPCAST_FLAGS=(--download-url-prefix "$URL_PREFIX" --release-notes-url-prefix "$URL_PREFIX")
if [ -n "${SPARKLE_ED_KEY_FILE:-}" ]; then
    GENERATE_APPCAST_FLAGS+=(--ed-key-file "$SPARKLE_ED_KEY_FILE")
fi
if [ -n "${SPARKLE_KEY_ACCOUNT:-}" ]; then
    GENERATE_APPCAST_FLAGS+=(--account "$SPARKLE_KEY_ACCOUNT")
fi

log "Generating signed appcast ($APPCAST_NAME)..."
# ${arr[@]+"${arr[@]}"}: an empty array is unbound under `set -u` in bash 3.2.
run "$GENERATE_APPCAST" ${GENERATE_APPCAST_FLAGS[@]+"${GENERATE_APPCAST_FLAGS[@]}"} "$UPDATES_DIR"

if [ "${DRY_RUN:-0}" != "1" ]; then
    [ -f "$APPCAST_PATH" ] \
        || die "generate_appcast did not produce $APPCAST_PATH"

    # generate_appcast silently omits sparkle:edSignature when the app's
    # SUPublicEDKey does not match the signing key; clients would then reject
    # the update. Require a signature on this release's enclosure.
    command -v xmllint >/dev/null 2>&1 || die "xmllint not found; cannot verify the appcast signature"
    _dmg_name="$(basename "$DMG_PATH")"
    _enc_xpath="//enclosure[contains(@url,\"/$_dmg_name\")]"
    _enc_url="$(xmllint --xpath "string($_enc_xpath/@url)" "$APPCAST_PATH" 2>/dev/null || true)"
    _enc_sig="$(xmllint --xpath "string($_enc_xpath/@*[local-name()='edSignature'])" "$APPCAST_PATH" 2>/dev/null || true)"
    [ -n "$_enc_url" ] || die "appcast has no enclosure for $_dmg_name"
    [ -n "$_enc_sig" ] \
        || die "appcast enclosure for $_dmg_name has no sparkle:edSignature. The app's SUPublicEDKey likely does not match the private key Sparkle signed with."
    case "$_enc_url" in
        "$URL_PREFIX"*) : ;;
        *) die "appcast enclosure URL $_enc_url does not start with $URL_PREFIX" ;;
    esac
fi

log "Sparkle appcast ready: $APPCAST_PATH"
