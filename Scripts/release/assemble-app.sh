#!/usr/bin/env bash
# assemble-app.sh — lay out Sator.app from swift build output.
#
# Used by release.sh (dist/Sator.app, release build) and by Scripts/run.sh
# (.build/Sator.app, debug build; it sets APP_BUNDLE and CONFIG).
#
# Output tree:
#   Sator.app/
#     Contents/
#       Info.plist              (rendered from AppShell/Info.plist.in)
#       PkgInfo                 (APPL????)
#       MacOS/Sator             (the executable)
#       MacOS/sator-mcp         (the MCP server AI clients start; it relays to the app)
#       Frameworks/Sparkle.framework
#       Resources/
#         AppIcon.icns          (compiled from AppShell/AppIcon.iconset, or a placeholder)
#         Sator_*.bundle        (SwiftPM resource bundles, when the package has any)
#         ThirdPartyNotices.txt (licenses of Sparkle, idevice and its Rust crates)
#
# Must run after a build for $CONFIG. The bin dir is always resolved here from
# the build configuration (--show-bin-path); an inherited SWIFT_BIN_DIR is
# ignored so assembly can never pick up a stale build.

set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./_env.sh
. "$_SCRIPT_DIR/_env.sh"

if [ "$CONFIG" = "release" ]; then
    _bin_args=(-c release --arch arm64)
else
    _bin_args=(-c "$CONFIG")
fi
if ! SWIFT_BIN_DIR="$(swift build \
    --package-path "$REPO_ROOT" \
    "${_bin_args[@]}" \
    --show-bin-path 2>/dev/null)"; then
    [ "${DRY_RUN:-0}" = "1" ] || die "swift build --show-bin-path failed"
    SWIFT_BIN_DIR="$REPO_ROOT/.build/arm64-apple-macosx/$CONFIG"
fi

command -v iconutil >/dev/null 2>&1 \
    || die "iconutil not found; install Xcode Command Line Tools"

log "Assembling $APP_BUNDLE..."

require_safe_app_bundle
run rm -rf "$APP_BUNDLE"
run mkdir -p "$APP_BUNDLE/Contents/MacOS"
run mkdir -p "$APP_BUNDLE/Contents/Frameworks"
run mkdir -p "$APP_BUNDLE/Contents/Resources"

# ----- PkgInfo --------------------------------------------------------------
# 8 bytes: "APPL" + 4-byte creator code. Generic "????" is standard for
# non-legacy apps and keeps Finder happy.
if [ "${DRY_RUN:-0}" != "1" ]; then
    printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"
else
    log "DRY-RUN: write APPL???? to $APP_BUNDLE/Contents/PkgInfo"
fi

# ----- Info.plist -----------------------------------------------------------
PLIST_SRC="$APPSHELL_DIR/Info.plist.in"
PLIST_DST="$APP_BUNDLE/Contents/Info.plist"

[ -f "$PLIST_SRC" ] || die "missing Info.plist template at $PLIST_SRC"

if [ "${DRY_RUN:-0}" != "1" ]; then
    sed -e "s|@VERSION@|${VERSION}|g" \
        -e "s|@BUILD@|${BUILD}|g" \
        -e "s|@BUNDLE_ID@|${BUNDLE_ID}|g" \
        -e "s|@MACOS_MIN_VERSION@|${MACOS_MIN_VERSION}|g" \
        -e "s|@SPARKLE_FEED_URL@|${SPARKLE_FEED_URL}|g" \
        -e "s|@SPARKLE_PUBLIC_ED_KEY@|${SPARKLE_PUBLIC_ED_KEY}|g" \
        "$PLIST_SRC" > "$PLIST_DST"
    # SUPublicEDKey is only written when a key is provided.
    if [ -z "$SPARKLE_PUBLIC_ED_KEY" ]; then
        plutil -remove SUPublicEDKey "$PLIST_DST"
    fi
    # Sanity check: no unsubstituted tokens should remain.
    # ERE because BSD grep's BRE does not treat \+ as repetition.
    if grep -qE '@[A-Z_]+@' "$PLIST_DST"; then
        die "Info.plist still has unsubstituted tokens; check $PLIST_DST"
    fi
    plutil -lint "$PLIST_DST" >/dev/null || die "rendered Info.plist is not valid: $PLIST_DST"
else
    log "DRY-RUN: render $PLIST_SRC -> $PLIST_DST"
fi

# ----- Executable -----------------------------------------------------------
run cp "$SWIFT_BIN_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
run chmod 0755 "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

run cp "$SWIFT_BIN_DIR/sator-mcp" "$APP_BUNDLE/Contents/MacOS/sator-mcp"
run chmod 0755 "$APP_BUNDLE/Contents/MacOS/sator-mcp"

# SwiftPM links Sparkle with @rpath/Sparkle.framework and gives the CLI
# executable @loader_path as its only local rpath. App bundles conventionally
# embed frameworks under Contents/Frameworks, so add that rpath before signing.
if [ "${DRY_RUN:-0}" != "1" ]; then
    if ! otool -l "$APP_BUNDLE/Contents/MacOS/$APP_NAME" | grep -q '@executable_path/../Frameworks'; then
        install_name_tool -add_rpath '@executable_path/../Frameworks' \
            "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
    fi
else
    log "DRY-RUN: install_name_tool -add_rpath @executable_path/../Frameworks $APP_BUNDLE/Contents/MacOS/$APP_NAME"
fi

# ----- Sparkle framework ----------------------------------------------------
SPARKLE_FRAMEWORK_SRC="$SWIFT_BIN_DIR/Sparkle.framework"
if [ "${DRY_RUN:-0}" != "1" ] && [ ! -d "$SPARKLE_FRAMEWORK_SRC" ]; then
    die "missing Sparkle.framework at $SPARKLE_FRAMEWORK_SRC (did swift build copy binary artifacts?)"
fi
run ditto "$SPARKLE_FRAMEWORK_SRC" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"

# ----- SwiftPM resource bundles ---------------------------------------------
# Optional: copied only when the package declares resources.
for _bundle in "$SWIFT_BIN_DIR"/Sator_*.bundle; do
    [ -d "$_bundle" ] || continue
    run cp -R "$_bundle" "$APP_BUNDLE/Contents/Resources/"
done

# ----- Third-party licenses -------------------------------------------------
# Their terms ask for the notices to go with every copy of the app.
SPARKLE_LICENSE="$REPO_ROOT/.build/checkouts/Sparkle/LICENSE"
IDEVICE_LICENSES="$REPO_ROOT/Vendor/idevice-licenses.txt"
NOTICES_DST="$APP_BUNDLE/Contents/Resources/ThirdPartyNotices.txt"
if [ "${DRY_RUN:-0}" = "1" ]; then
    log "DRY-RUN: write $NOTICES_DST"
elif [ -f "$SPARKLE_LICENSE" ] && [ -f "$IDEVICE_LICENSES" ]; then
    {
        printf 'Sator includes the software below, under these licenses.\n\nSparkle\n\n'
        cat "$SPARKLE_LICENSE"
        printf '\nidevice and the Rust code it uses\n\n'
        cat "$IDEVICE_LICENSES"
    } > "$NOTICES_DST"
elif [ "$CONFIG" = "release" ]; then
    die "missing third-party licenses: need $SPARKLE_LICENSE and $IDEVICE_LICENSES (run Scripts/build-idevice.sh)"
else
    warn "no third-party licenses in this debug build; Scripts/build-idevice.sh writes them"
fi

# ----- App icon -------------------------------------------------------------
ICONSET_SRC="$APPSHELL_DIR/AppIcon.iconset"
if [ "${DRY_RUN:-0}" != "1" ]; then
    ICONSET_BUILD_PARENT="$(mktemp -d -t sator-iconset-XXXXXX)"
    trap 'rm -rf "$ICONSET_BUILD_PARENT"' EXIT
else
    ICONSET_BUILD_PARENT="${TMPDIR:-/tmp}/sator-iconset-DRYRUN"
fi
ICONSET_BUILD="$ICONSET_BUILD_PARENT/AppIcon.iconset"
run mkdir -p "$ICONSET_BUILD"

# No 16 or 32 px images: macOS draws those on a gray tile, whatever their shape,
# but scales the larger ones down without it.
REQUIRED_SIZES=(
    "64:icon_32x32@2x.png"
    "128:icon_128x128.png"
    "256:icon_128x128@2x.png"
    "256:icon_256x256.png"
    "512:icon_256x256@2x.png"
    "512:icon_512x512.png"
    "1024:icon_512x512@2x.png"
)

missing=0
for spec in "${REQUIRED_SIZES[@]}"; do
    name="${spec##*:}"
    [ -f "$ICONSET_SRC/$name" ] || missing=$((missing + 1))
done

# The generated placeholder is cached so Scripts/run.sh doesn't spend seconds
# compiling the generator on every launch; it is rebuilt when the generator or this script changes.
PLACEHOLDER_ICNS="$REPO_ROOT/.build/placeholder-AppIcon.icns"
ICON_DONE=0

if [ "$missing" -eq 0 ]; then
    log "Using real icon PNGs from $ICONSET_SRC"
    for spec in "${REQUIRED_SIZES[@]}"; do
        name="${spec##*:}"
        run cp "$ICONSET_SRC/$name" "$ICONSET_BUILD/$name"
    done
elif [ -f "$PLACEHOLDER_ICNS" ] && [ "$PLACEHOLDER_ICNS" -nt "$_SCRIPT_DIR/gen-placeholder-icon.swift" ] \
    && [ "$PLACEHOLDER_ICNS" -nt "$_SCRIPT_DIR/assemble-app.sh" ]; then
    log "Using cached placeholder icon"
    run cp "$PLACEHOLDER_ICNS" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
    ICON_DONE=1
else
    warn "$missing/${#REQUIRED_SIZES[@]} icon PNGs missing in $ICONSET_SRC"
    warn "Generating placeholder icon. Ship real artwork before public release."
    if [ "${DRY_RUN:-0}" != "1" ]; then
        swift "$_SCRIPT_DIR/gen-placeholder-icon.swift" 1024 "$ICONSET_BUILD/_master.png"
        for spec in "${REQUIRED_SIZES[@]}"; do
            size="${spec%%:*}"
            name="${spec##*:}"
            sips -z "$size" "$size" "$ICONSET_BUILD/_master.png" \
                --out "$ICONSET_BUILD/$name" >/dev/null
        done
        rm -f "$ICONSET_BUILD/_master.png"
    else
        log "DRY-RUN: synthesize 10 placeholder PNGs via swift + sips"
    fi
fi

if [ "$ICON_DONE" != "1" ]; then
    run iconutil -c icns "$ICONSET_BUILD" \
        -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
    if [ "$missing" -ne 0 ] && [ "${DRY_RUN:-0}" != "1" ]; then
        mkdir -p "$(dirname "$PLACEHOLDER_ICNS")"
        cp "$APP_BUNDLE/Contents/Resources/AppIcon.icns" "$PLACEHOLDER_ICNS"
    fi
fi

log "Assembled $APP_BUNDLE"
