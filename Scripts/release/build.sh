#!/usr/bin/env bash
# build.sh — swift build wrapper for the release pipeline.
#
# Builds the Sator executable in release configuration for arm64, building
# Vendor/CIDevice.xcframework first when it is missing.
#
# assemble-app.sh resolves the bin dir itself from the build configuration.

set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./_env.sh
. "$_SCRIPT_DIR/_env.sh"

log "Building $APP_NAME $VERSION ($BUILD) for arm64-apple-macosx..."

# The static idevice library is not committed (Vendor/ is gitignored); a clean
# checkout or the publish.sh worktree has to produce it first.
if [ ! -d "$REPO_ROOT/Vendor/CIDevice.xcframework" ] || [ ! -f "$REPO_ROOT/Vendor/idevice-licenses.txt" ]; then
    log "Vendor/CIDevice.xcframework or its licenses missing; running Scripts/build-idevice.sh..."
    run "$SCRIPTS_DIR/build-idevice.sh"
    if [ "${DRY_RUN:-0}" != "1" ]; then
        [ -d "$REPO_ROOT/Vendor/CIDevice.xcframework" ] \
            || die "build-idevice.sh did not produce Vendor/CIDevice.xcframework"
    fi
fi

# Package.swift reads this: the released app needs a license to apply, and one built from
# source without it doesn't.
export SATOR_LICENSING=1

run swift build \
    --package-path "$REPO_ROOT" \
    -c release \
    --arch arm64 \
    --product "$APP_NAME"
run swift build \
    --package-path "$REPO_ROOT" \
    -c release \
    --arch arm64 \
    --product sator-mcp

# --show-bin-path is non-destructive, always safe to run even under --dry-run.
# Under --dry-run the package may not exist yet, so fall back to the usual path.
if ! _bin_dir="$(swift build \
    --package-path "$REPO_ROOT" \
    -c release \
    --arch arm64 \
    --show-bin-path 2>/dev/null)"; then
    [ "${DRY_RUN:-0}" = "1" ] || die "swift build --show-bin-path failed"
    _bin_dir="$REPO_ROOT/.build/arm64-apple-macosx/release"
fi

if [ "${DRY_RUN:-0}" != "1" ]; then
    [ -x "$_bin_dir/$APP_NAME" ] \
        || die "swift build did not produce $_bin_dir/$APP_NAME"
    [ -x "$_bin_dir/sator-mcp" ] \
        || die "swift build did not produce $_bin_dir/sator-mcp"
fi

log "Built $_bin_dir/$APP_NAME"
