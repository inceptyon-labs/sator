#!/usr/bin/env bash
# Shared environment + helpers for the release pipeline.
#
# This file is sourced (not executed) by Scripts/release.sh and every
# sub-script under Scripts/release/. It:
#
#   - Resolves VERSION, BUILD, and signing/notarization identities from the
#     environment, a gitignored .env.release, and the current git state.
#   - Exposes a `run` helper that honors DRY_RUN so sub-scripts can be
#     written in a single style and smoke-tested without touching codesign,
#     notarytool, or the filesystem destructively.
#   - Defines paths (REPO_ROOT, DIST_DIR, APP_BUNDLE, …) once so sub-scripts
#     don't drift.
#
# Idempotent: sourcing this file twice is a no-op.

# shellcheck disable=SC2155
if [ -n "${SATOR_RELEASE_ENV_LOADED:-}" ]; then
    return 0
fi
SATOR_RELEASE_ENV_LOADED=1

set -euo pipefail

# ----- Paths ----------------------------------------------------------------

# _env.sh lives at Scripts/release/_env.sh; REPO_ROOT is two levels up.
_ENV_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export REPO_ROOT="$(cd "$_ENV_DIR/../.." && pwd)"
export SCRIPTS_DIR="$REPO_ROOT/Scripts"
export RELEASE_SCRIPTS_DIR="$SCRIPTS_DIR/release"
export APPSHELL_DIR="$REPO_ROOT/AppShell"
export DIST_DIR="$REPO_ROOT/dist"
export APP_NAME="Sator"
# Scripts/run.sh overrides APP_BUNDLE (and CONFIG) to assemble a debug app under .build/.
export APP_BUNDLE="${APP_BUNDLE:-$DIST_DIR/$APP_NAME.app}"
export CONFIG="${CONFIG:-release}"
# DMG_PATH depends on VERSION which is resolved below; re-export after.

# ----- Logging helpers ------------------------------------------------------

# log messages go to stderr so sub-scripts' stdout can be captured cleanly.
log()   { printf '==> %s\n' "$*" >&2; }
warn()  { printf 'warn: %s\n' "$*" >&2; }
die()   { printf 'error: %s\n' "$*" >&2; exit 1; }

# run: execute a command, honoring DRY_RUN. Use for any externally visible
# action (codesign, notarytool, ditto, stapler, cp, rm). Internal plumbing
# (e.g. reading files) should call commands directly.
run() {
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY-RUN: %s\n' "$*" >&2
    else
        "$@"
    fi
}

# changelog_section <version>: print what's under the version's heading in CHANGELOG.md, such as
# "## [0.1.0] - 2026-12-31". Fails when there's no such heading, or nothing under it.
changelog_section() {
    awk -v version="$1" '
        /^##[[:space:]]/ {
            if (found) exit
            name = $2; gsub(/[][]/, "", name); sub(/^v/, "", name)
            found = (name == version)
            next
        }
        found && (started || NF) { started = 1; print; if ($0 !~ /^#/ && $0 ~ /[^[:space:]]/) filled = 1 }
        END { exit !filled }
    ' "$REPO_ROOT/CHANGELOG.md"
}

# file_lock_free <path>: succeed when no process holds an exclusive flock on
# <path>. A diskimages-helper left behind by `hdiutil create` can keep the
# finished DMG attached under that lock, and notarytool waits on it forever
# before uploading anything. That is how the 0.4.13 publish hung for hours.
file_lock_free() {
    perl -MFcntl=:flock -e \
        'open(my $f, "<", $ARGV[0]) or exit 2; exit(flock($f, LOCK_SH | LOCK_NB) ? 0 : 1)' \
        "$1"
}

# require_safe_app_bundle: APP_BUNDLE gets `rm -rf`ed by assemble-app.sh, and
# it can arrive from the environment. Accept only <repo>/.build/Sator.app or
# <repo>/dist/Sator.app.
require_safe_app_bundle() {
    local path="${APP_BUNDLE%/}" dir dir_p root
    [ "$(basename "$path")" = "$APP_NAME.app" ] \
        || die "refusing APP_BUNDLE=$APP_BUNDLE: basename must be $APP_NAME.app"
    dir="$(dirname "$path")"
    dir_p="$(cd "$dir" 2>/dev/null && pwd -P || printf '%s' "$dir")"
    for root in "$REPO_ROOT/.build" "$REPO_ROOT/dist"; do
        [ "$dir" = "$root" ] && return 0
        [ "$dir_p" = "$root" ] && return 0
        [ -d "$root" ] && [ "$dir_p" = "$(cd "$root" && pwd -P)" ] && return 0
    done
    die "refusing APP_BUNDLE=$APP_BUNDLE: must sit directly in $REPO_ROOT/.build or $REPO_ROOT/dist"
}

# find_sparkle_tool <name>: print the path of a Sparkle CLI (generate_appcast,
# generate_keys) from the SwiftPM binary artifacts, or nothing.
find_sparkle_tool() {
    local name="$1" candidate
    for candidate in \
        "$REPO_ROOT/.build/artifacts/sparkle/Sparkle/bin/$name" \
        "$REPO_ROOT/.build/artifacts/sparkle/bin/$name"
    do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    find "$REPO_ROOT/.build/artifacts" -path "*/bin/$name" -perm -111 -print 2>/dev/null | head -1 || true
}

# ----- Optional .env.release ------------------------------------------------
# .env.release is gitignored; holds SIGNING_IDENTITY / NOTARY_PROFILE / SPARKLE_PUBLIC_ED_KEY.
# Precedence: CLI flags > exported environment > .env.release > defaults.
# The file is sourced as shell code, so afterwards every variable that was
# already set in the environment is restored. The flag variables are always
# restored (or unset) and can never come from the file.

if [ -f "$REPO_ROOT/.env.release" ]; then
    # .env.release is sourced as shell code (supports substitutions, comments,
    # etc.). Enforce 0600 so a shared checkout doesn't become a code-exec
    # vector via someone else writing the file.
    _env_perms="$(stat -f '%A' "$REPO_ROOT/.env.release" 2>/dev/null || echo "")"
    case "$_env_perms" in
        600|400) : ;;
        "") : ;;  # stat unavailable; skip check rather than blocking the build
        *)
            printf 'error: .env.release must be mode 0600 (is %s). Run: chmod 600 .env.release\n' "$_env_perms" >&2
            exit 1
            ;;
    esac
    unset _env_perms
    _keep_names="DRY_RUN SNAPSHOT ALLOW_DIRTY CI_MODE APP_BUNDLE CONFIG VERSION BUILD \
        SIGNING_IDENTITY NOTARY_PROFILE NOTARY_API_KEY_PATH NOTARY_API_KEY_ID NOTARY_API_ISSUER_ID \
        SPARKLE_PUBLIC_ED_KEY SPARKLE_FEED_URL SPARKLE_ED_KEY_FILE SPARKLE_KEY_ACCOUNT \
        SPARKLE_UPDATES_DIR SPARKLE_DOWNLOAD_URL_PREFIX \
        TEAM_ID BUNDLE_ID MACOS_MIN_VERSION RELEASE_REPO TAP_REPO WEBSITE_REPO \
        SATOR_SKIP_SMOKE_TEST SATOR_SMOKE_TIMEOUT"
    _restore=""
    for _n in $_keep_names; do
        if [ -n "${!_n+x}" ]; then
            _restore="$_restore$(printf 'export %s=%q;' "$_n" "${!_n}")"
        else
            # Unset before: the file may provide it, except for the flags,
            # which must never come from the file.
            case "$_n" in
                DRY_RUN|SNAPSHOT|ALLOW_DIRTY|CI_MODE) _restore="$_restore unset $_n;" ;;
            esac
        fi
    done
    # shellcheck disable=SC1091
    set -a
    . "$REPO_ROOT/.env.release"
    set +a
    eval "$_restore"
    unset _keep_names _restore _n
fi

# ----- Version / build resolution -------------------------------------------
# VERSION:
#   - Explicit env VERSION wins (useful for --snapshot, CI dispatches).
#   - Otherwise, `git describe --tags --abbrev=0` on HEAD.
# BUILD: short SHA, always derived from git.

_resolve_version() {
    if [ -n "${VERSION:-}" ]; then
        return 0
    fi

    if git -C "$REPO_ROOT" describe --tags --exact-match HEAD >/dev/null 2>&1; then
        VERSION="$(git -C "$REPO_ROOT" describe --tags --exact-match HEAD)"
        VERSION="${VERSION#v}"
    elif [ "${SNAPSHOT:-0}" = "1" ]; then
        # CFBundleShortVersionString must stay three integers; the SHA goes
        # into the artifact filename (ARTIFACT_VERSION) only.
        VERSION="0.0.0"
        ARTIFACT_VERSION="0.0.0-${BUILD_SHA}"
    else
        die "HEAD is not on a tag. Use --snapshot for dev builds or git tag vX.Y.Z first."
    fi
    export VERSION
}

_resolve_build() {
    if [ -n "${BUILD:-}" ]; then
        return 0
    fi
    # CFBundleVersion must be dotted-numeric (Apple notary validates).
    # Use commit count since the root; monotonically increasing.
    BUILD="$(git -C "$REPO_ROOT" rev-list --count HEAD 2>/dev/null || echo "0")"
    export BUILD
}

_resolve_build_sha() {
    # Short SHA for diagnostics / log paths / snapshot VERSION suffixes.
    # NOT used for CFBundleVersion (non-numeric).
    BUILD_SHA="$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo "unknown")"
    export BUILD_SHA
}

_resolve_build_sha
_resolve_version
_resolve_build

# DMG_PATH is derived from the resolved VERSION; export once so all scripts
# agree on the name. Untagged snapshots carry the SHA here, not in VERSION.
export ARTIFACT_VERSION="${ARTIFACT_VERSION:-$VERSION}"
export DMG_PATH="$DIST_DIR/${APP_NAME}-${ARTIFACT_VERSION}.dmg"

# ----- Bundle identity defaults ---------------------------------------------

export BUNDLE_ID="${BUNDLE_ID:-com.inceptyon.sator}"
export TEAM_ID="${TEAM_ID:-3T877KDT79}"
export MACOS_MIN_VERSION="${MACOS_MIN_VERSION:-26.0}"
export SPARKLE_FEED_URL="${SPARKLE_FEED_URL:-https://github.com/inceptyon-labs/sator/releases/latest/download/appcast.xml}"
export SPARKLE_PUBLIC_ED_KEY="${SPARKLE_PUBLIC_ED_KEY:-}"

# GitHub Releases host the DMG, appcast and release notes. The feed URL stays
# on releases/latest/download; enclosure and notes URLs must be tag-specific
# so they keep working after the next release.
export RELEASE_REPO="${RELEASE_REPO:-inceptyon-labs/sator}"
export TAP_REPO="${TAP_REPO:-inceptyon-labs/homebrew-tap}"
export WEBSITE_REPO="${WEBSITE_REPO:-inceptyon-labs/sator-website}"
export RELEASE_TAG="v${VERSION}"
export DOWNLOAD_URL_PREFIX="https://github.com/${RELEASE_REPO}/releases/download/${RELEASE_TAG}/"
export SPARKLE_UPDATES_DIR="${SPARKLE_UPDATES_DIR:-$DIST_DIR/sparkle-updates}"
export APPCAST_NAME="$(basename "$SPARKLE_FEED_URL")"
export APPCAST_PATH="$SPARKLE_UPDATES_DIR/$APPCAST_NAME"
export RELEASE_NOTES_MD_PATH="$SPARKLE_UPDATES_DIR/$(basename "$DMG_PATH" .dmg).md"
export RELEASE_NOTES_HTML_PATH="$SPARKLE_UPDATES_DIR/$(basename "$DMG_PATH" .dmg).html"

require_safe_app_bundle

# ----- Flag defaults --------------------------------------------------------
# release.sh parses flags and exports these before sourcing sub-scripts.
export SNAPSHOT="${SNAPSHOT:-0}"
export DRY_RUN="${DRY_RUN:-0}"
export ALLOW_DIRTY="${ALLOW_DIRTY:-0}"
export CI_MODE="${CI_MODE:-0}"

# Under --dry-run, supply placeholder credentials so sub-scripts can exercise
# their code paths without real signing material. Sub-scripts still gate
# actual codesign/notarytool invocations on DRY_RUN, so nothing leaves the
# local machine.
if [ "$DRY_RUN" = "1" ]; then
    export SIGNING_IDENTITY="${SIGNING_IDENTITY:-DRYRUN-PLACEHOLDER-IDENTITY}"
    export NOTARY_PROFILE="${NOTARY_PROFILE:-DRYRUN-PLACEHOLDER-PROFILE}"
    export SPARKLE_PUBLIC_ED_KEY="${SPARKLE_PUBLIC_ED_KEY:-DRYRUN-SPARKLE-PUBLIC-ED-KEY}"
fi
