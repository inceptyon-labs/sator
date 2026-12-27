#!/usr/bin/env bash
# Scripts/publish.sh — local-Mac one-shot publish.
#
# Wraps Scripts/release.sh and then publishes the result: creates a GitHub
# Release with the DMG + appcast, and pushes Casks/sator.rb to the Homebrew
# tap. VERSION, artifact paths and repo names come from Scripts/release/_env.sh,
# the same file release.sh and appcast.sh use.
#
# Usage:
#   git tag vX.Y.Z
#   ./Scripts/publish.sh
#
# Outputs (in addition to release.sh's outputs under dist/):
#   - GitHub Release vX.Y.Z on $RELEASE_REPO with Sator-X.Y.Z.dmg + appcast.xml.
#   - Casks/sator.rb committed and pushed to $TAP_REPO.
#   - The version and download link committed and pushed to $WEBSITE_REPO.

set -euo pipefail

usage() {
    cat <<'USAGE'
usage: ./Scripts/publish.sh [options]

Cut a release locally: build, sign, notarize, package, then publish to
GitHub Releases, update the website's download link and bump the Homebrew tap
cask.

Options:
  --skip-tap       Skip the tap-cask push (still creates the GitHub Release).
                   Useful when the tap repo is offline or you're testing.
  --skip-release   Skip the GitHub Release upload and the tap push. Stops
                   after release.sh produces dist/Sator-<version>.dmg
                   and dist/sparkle-updates/appcast.xml.
  --tap-only       Re-render and push the cask from the already-published
                   release's DMG (downloaded from the GitHub Release), and
                   update the website. No build, no release creation. Use
                   after a failed tap push.
  --dry-run        Pass through to release.sh (no signing, no notarytool,
                   no filesystem writes). Implies --skip-release and --skip-tap.
  --allow-dirty    Allow a dirty git tree. Default: refuse.
  -h, --help       Show this help.

Required environment (set in .env.release — gitignored — or exported):
  TEAM_ID, SIGNING_IDENTITY, NOTARY_PROFILE, SPARKLE_PUBLIC_ED_KEY,
  SPARKLE_FEED_URL. See Scripts/release/README.md and .env.release.example.

Required tools: swift, gh, git, shasum (codesign/notarytool/stapler/etc are
checked by release.sh's preflight).
USAGE
}

SKIP_TAP=0
SKIP_RELEASE=0
TAP_ONLY=0
# Precedence: CLI flags > exported environment > defaults.
DRY_RUN="${DRY_RUN:-0}"
ALLOW_DIRTY="${ALLOW_DIRTY:-0}"

RELEASE_FLAGS=()

while [ $# -gt 0 ]; do
    case "$1" in
        --skip-tap)     SKIP_TAP=1 ;;
        --skip-release) SKIP_RELEASE=1; SKIP_TAP=1 ;;
        --tap-only)     TAP_ONLY=1 ;;
        --dry-run)      DRY_RUN=1 ;;
        --allow-dirty)  ALLOW_DIRTY=1 ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'publish.sh: unknown flag: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [ "$DRY_RUN" = 1 ]; then
    SKIP_RELEASE=1
    SKIP_TAP=1
    RELEASE_FLAGS+=(--dry-run --snapshot)
fi
if [ "$ALLOW_DIRTY" = 1 ]; then
    RELEASE_FLAGS+=(--allow-dirty)
fi
if [ "$TAP_ONLY" = 1 ] && { [ "$DRY_RUN" = 1 ] || [ "$SKIP_TAP" = 1 ] || [ "$SKIP_RELEASE" = 1 ]; }; then
    printf 'publish.sh: --tap-only cannot be combined with --dry-run, --skip-tap or --skip-release\n' >&2
    exit 2
fi

# release.sh's --ci removes dist/ unconditionally (no interactive prompt) and
# implies --allow-dirty for worktree checkouts. For local publish we want the
# non-interactive sweep, but we want the dirty-tree check to be ours, not
# release.sh's, so we can give a publish-specific error message.
if [ "$DRY_RUN" != 1 ]; then
    RELEASE_FLAGS+=(--ci)
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# ----- Preflight ------------------------------------------------------------

# Tag must exist on HEAD and start with v; checked before the shared
# environment so the publish-specific wording fires before any heavy work.
if [ "$DRY_RUN" != 1 ]; then
    if ! git describe --tags --exact-match HEAD >/dev/null 2>&1; then
        printf 'error: HEAD is not on a tag. Run: git tag vX.Y.Z (or use --dry-run for a snapshot smoke test)\n' >&2
        exit 1
    fi
    _head_tag="$(git describe --tags --exact-match HEAD)"
    case "$_head_tag" in
        v*) : ;;
        *)  printf "error: tag '%s' must start with 'v' (e.g. v0.2.0)\n" "$_head_tag" >&2; exit 1 ;;
    esac
fi

# One source of truth for VERSION, DMG_PATH, APPCAST_PATH, release notes paths,
# RELEASE_REPO and TAP_REPO: the same file release.sh and appcast.sh source.
if [ "$DRY_RUN" = 1 ]; then
    export SNAPSHOT=1
fi
export DRY_RUN ALLOW_DIRTY
# shellcheck source=./release/_env.sh
. "$REPO_ROOT/Scripts/release/_env.sh"

TAG="$RELEASE_TAG"
REPO_SLUG="$RELEASE_REPO"
if [ "$DRY_RUN" != 1 ] && [ "$TAG" != "$_head_tag" ]; then
    die "VERSION=$VERSION (from the environment?) does not match HEAD's tag $_head_tag."
fi

# Tools used by publish.sh itself (release.sh checks its own).
if [ "$SKIP_RELEASE" != 1 ]; then
    command -v gh >/dev/null 2>&1 \
        || die "gh CLI not installed. brew install gh && gh auth login. See Scripts/release/README.md."
    if ! gh auth status >/dev/null 2>&1; then
        die "gh CLI not authenticated. Run: gh auth login"
    fi
fi
command -v shasum >/dev/null 2>&1 || die "shasum not found (macOS system tool)"
command -v git >/dev/null 2>&1 || die "git not found"

# Refuse a dirty tree unless explicitly opted in (nothing is built for --tap-only).
if [ "$ALLOW_DIRTY" != 1 ] && [ "$DRY_RUN" != 1 ] && [ "$TAP_ONLY" != 1 ]; then
    if [ -n "$(git status --porcelain)" ]; then
        die "git working tree is dirty. Commit / stash first, or pass --allow-dirty."
    fi
fi

# Every gh call below passes --repo "$REPO_SLUG" (RELEASE_REPO), never the
# repo `gh` would infer from the working directory. `origin` must be that same
# repo, because the tag is pushed there.
if [ "$SKIP_RELEASE" != 1 ] && [ "$DRY_RUN" != 1 ]; then
    _origin_url="$(git remote get-url origin 2>/dev/null)" || die "no 'origin' remote"
    _origin_slug="$(printf '%s' "$_origin_url" | sed -E 's#^.*github\.com[:/]##; s#\.git$##')"
    _lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
    [ "$(_lower "$_origin_slug")" = "$(_lower "$REPO_SLUG")" ] \
        || die "origin is $_origin_slug but releases go to $REPO_SLUG. Fix the remote or set RELEASE_REPO."
    gh repo view "$REPO_SLUG" >/dev/null 2>&1 || die "cannot access $REPO_SLUG via gh."
fi

# Commit the tag points to on $REPO_SLUG itself (via the API), peeling an
# annotated tag. Prints nothing when the tag does not exist there.
remote_tag_commit() {
    local out type sha
    if ! out="$(gh api "repos/$REPO_SLUG/git/ref/tags/$TAG" --jq '.object.type + " " + .object.sha' 2>&1)"; then
        case "$out" in
            *"Not Found"*|*"404"*) return 0 ;;
            *) printf '%s\n' "$out" >&2; return 1 ;;
        esac
    fi
    type="${out%% *}"; sha="${out##* }"
    if [ "$type" = "tag" ]; then
        sha="$(gh api "repos/$REPO_SLUG/git/tags/$sha" --jq '.object.sha')" || return 1
    fi
    printf '%s\n' "$sha"
}

assert_remote_tag_matches() {
    local local_commit remote_commit
    local_commit="$(git rev-parse "$TAG^{commit}")"
    remote_commit="$(remote_tag_commit)" || die "could not query $REPO_SLUG for tag $TAG"
    if [ -n "$remote_commit" ] && [ "$remote_commit" != "$local_commit" ]; then
        die "$REPO_SLUG's $TAG points at ${remote_commit:0:7} but the local $TAG is ${local_commit:0:7}. Re-point one of them before publishing."
    fi
}

# Stage 3, shared by the normal path and --tap-only: render the cask from a DMG
# sha256 and push it to the tap.
push_tap() {
    local dmg_sha="$1"
    log "DMG sha256: $dmg_sha"

    # Confirm we can write the tap before producing the cask file.
    gh repo view "$TAP_REPO" >/dev/null 2>&1 \
        || die "cannot access $TAP_REPO via gh. Confirm membership and rerun: gh auth refresh -s repo"

    TAP_DIR="$(mktemp -d -t sator-tap-XXXXXX)"
    log "Cloning $TAP_REPO into $TAP_DIR..."
    gh repo clone "$TAP_REPO" "$TAP_DIR" -- --depth 1 >/dev/null

    mkdir -p "$TAP_DIR/Casks"
    "$REPO_ROOT/Scripts/release/render-cask.sh" \
        --version "$VERSION" \
        --sha256  "$dmg_sha" \
        --repo    "$REPO_SLUG" \
        > "$TAP_DIR/Casks/sator.rb"

    (
        cd "$TAP_DIR"
        git add Casks/sator.rb
        # `git diff --cached --quiet` is the right check after `git add`: it
        # exits non-zero when there's anything to commit (new file or modified
        # file), zero when the staged tree matches HEAD. A plain
        # `git diff --quiet -- Casks/sator.rb` would silently miss a fresh
        # add since untracked files aren't in the diff at all.
        if git diff --cached --quiet; then
            log "Cask already up to date for $VERSION on $TAP_REPO"
        else
            git commit -m "Update sator to $VERSION"
            git push origin HEAD
            log "Pushed Casks/sator.rb to $TAP_REPO"
        fi
    )
}

# Tell reporters where their fix shipped. It never fails the release, and skips issues
# that already have this version's comment.
close_shipped_issues() {
    BUILD="$BUILD" "$REPO_ROOT/Scripts/close-shipped-issues.sh" "$VERSION" \
        "Update from the app, or \`brew upgrade --cask sator\`."
}

# Point the website's download button at this release. It never fails the release either.
sync_website() {
    "$REPO_ROOT/Scripts/release/sync-website.sh" "$VERSION"
}

# Single cleanup hook for every temp dir we create below. Set before any of
# them exist so an early failure still tidies up.
BUILD_PARENT=""
TAP_DIR=""
DMG_DL_DIR=""
cleanup() {
    if [ -n "$BUILD_PARENT" ] && [ -d "$BUILD_PARENT" ]; then
        git -C "$REPO_ROOT" worktree remove --force "$BUILD_PARENT/src" 2>/dev/null || true
        rm -rf "$BUILD_PARENT"
        git -C "$REPO_ROOT" worktree prune 2>/dev/null || true
    fi
    if [ -n "$TAP_DIR" ]; then rm -rf "$TAP_DIR"; fi
    if [ -n "$DMG_DL_DIR" ]; then rm -rf "$DMG_DL_DIR"; fi
}
trap cleanup EXIT

# ----- --tap-only: cask from the already-published release ------------------

if [ "$TAP_ONLY" = 1 ]; then
    log "Tap-only: re-publishing the cask for Sator $VERSION (tag $TAG) from $REPO_SLUG..."
    gh release view "$TAG" --repo "$REPO_SLUG" >/dev/null 2>&1 \
        || die "no GitHub release $TAG on $REPO_SLUG; nothing to take the DMG from. Run a full publish."
    DMG_DL_DIR="$(mktemp -d -t sator-dmg-dl-XXXXXX)"
    gh release download "$TAG" --repo "$REPO_SLUG" \
        --pattern "$(basename "$DMG_PATH")" --dir "$DMG_DL_DIR" \
        || die "could not download $(basename "$DMG_PATH") from release $TAG"
    push_tap "$(shasum -a 256 "$DMG_DL_DIR/$(basename "$DMG_PATH")" | awk '{print $1}')"
    sync_website
    close_shipped_issues
    log ""
    log "Tap-only publish complete."
    log "  Tap: https://github.com/$TAP_REPO/blob/HEAD/Casks/sator.rb"
    exit 0
fi

# Refuse to clobber an existing GitHub release on the same tag.
if [ "$SKIP_RELEASE" != 1 ] && [ "$DRY_RUN" != 1 ]; then
    if gh release view "$TAG" --repo "$REPO_SLUG" >/dev/null 2>&1; then
        die "GitHub release $TAG already exists on $REPO_SLUG. Bump the tag (e.g. $(echo "$VERSION" | awk -F. '{print "v"$1"."$2"."$3+1}')) and re-cut, or use --tap-only to redo just the cask."
    fi
    # The GitHub release must sit on the commit we build. Catch a conflicting
    # remote tag here, before the long build; the tag is pushed (if absent)
    # just before the release is created, and checked again then.
    assert_remote_tag_matches
fi

log "Publishing Sator $VERSION (tag $TAG)..."

# ----- Stage 1: build, sign, notarize, package ------------------------------
#
# Build from a pristine git worktree checked out at $TAG, NOT in-place from
# REPO_ROOT. This guarantees the artifact is exactly the tagged commit and
# isolates the build from any edits made to the working tree while the
# multi-minute build + notarize runs (an in-place build will silently bake in
# whatever happens to be on disk when each file compiles). .build/ and
# .env.release are gitignored, so the worktree gets a fresh SPM build and we
# hand-copy .env.release — the only build input git doesn't carry.
if [ "$DRY_RUN" = 1 ]; then
    # Snapshot smoke test: there's no tag to check out, and nothing gets signed
    # or published. Build in place.
    log "Running Scripts/release.sh ${RELEASE_FLAGS[*]} (in-place, dry-run)..."
    "$REPO_ROOT/Scripts/release.sh" "${RELEASE_FLAGS[@]}"
else
    BUILD_PARENT="$(mktemp -d -t sator-build-XXXXXX)"
    BUILD_ROOT="$BUILD_PARENT/src"
    log "Checking out $TAG into a clean build worktree..."
    git worktree add --detach "$BUILD_ROOT" "$TAG" >/dev/null
    if [ -f "$REPO_ROOT/.env.release" ]; then
        cp -p "$REPO_ROOT/.env.release" "$BUILD_ROOT/.env.release"
    fi
    log "Running Scripts/release.sh ${RELEASE_FLAGS[*]} (clean worktree @ $TAG)..."
    # _env.sh exported these for this checkout; the worktree has to derive its own. An
    # updates folder set by the user stays, since both sides then agree on it.
    CLEAR_PATHS=(-u APP_BUNDLE)
    if [ "$SPARKLE_UPDATES_DIR" = "$DIST_DIR/sparkle-updates" ]; then
        CLEAR_PATHS+=(-u SPARKLE_UPDATES_DIR)
    fi
    ( cd "$BUILD_ROOT" && env "${CLEAR_PATHS[@]}" ./Scripts/release.sh "${RELEASE_FLAGS[@]}" )

    # Mirror the build output back to the canonical dist/ so downstream stages
    # and the documented "artifacts live in dist/" contract are unchanged, and
    # the artifacts survive the worktree cleanup below.
    rm -rf "$REPO_ROOT/dist"
    mkdir -p "$REPO_ROOT/dist"
    cp -R "$BUILD_ROOT/dist/." "$REPO_ROOT/dist/"
fi

# DMG_PATH, APPCAST_PATH, RELEASE_NOTES_*_PATH come from _env.sh, so they are
# exactly what release.sh and appcast.sh produced.
NOTES_PATH="$RELEASE_NOTES_MD_PATH"
NOTES_HTML_PATH="$RELEASE_NOTES_HTML_PATH"

if [ "$SKIP_RELEASE" = 1 ]; then
    log "Stopped after build (per --skip-release / --dry-run)."
    log "  DMG:     $DMG_PATH"
    log "  Appcast: $APPCAST_PATH"
    exit 0
fi

[ -f "$DMG_PATH" ]     || die "expected DMG not found: $DMG_PATH"
[ -f "$APPCAST_PATH" ] || die "expected appcast not found: $APPCAST_PATH"

# release.sh's appcast.sh produces a per-version markdown notes file from the
# CHANGELOG. If something went sideways and it's missing, fall back to a stub
# rather than failing the publish.
if [ ! -f "$NOTES_PATH" ]; then
    warn "release notes not found at $NOTES_PATH; writing fallback"
    printf '# Sator %s\n\nSee CHANGELOG.md for details.\n' "$VERSION" > "$NOTES_PATH"
fi

# ----- Stage 2: GitHub Release ----------------------------------------------

# The appcast references the DMG and release notes by tag-specific URL
# (.../releases/download/vX.Y.Z/...), so the signed notes file must be
# uploaded as a release asset — not merely used as the release body — or
# Sparkle's release-notes pane spins forever fetching a missing file.
RELEASE_ASSETS=("$DMG_PATH" "$APPCAST_PATH" "$NOTES_PATH")
[ -f "$NOTES_HTML_PATH" ] && RELEASE_ASSETS+=("$NOTES_HTML_PATH")

_existing_tag_commit="$(remote_tag_commit)" || die "could not query $REPO_SLUG for tag $TAG"
if [ -z "$_existing_tag_commit" ]; then
    log "Pushing tag $TAG to origin ($REPO_SLUG)..."
    git push origin "refs/tags/$TAG"
fi
# Re-verify on the same repo the release is created on, right before creating it.
assert_remote_tag_matches

log "Creating GitHub Release $TAG on $REPO_SLUG..."
gh release create "$TAG" \
    --repo "$REPO_SLUG" \
    --verify-tag \
    --title "Sator $VERSION" \
    --notes-file "$NOTES_PATH" \
    "${RELEASE_ASSETS[@]}"

sync_website

# ----- Stage 3: Homebrew tap cask -------------------------------------------

if [ "$SKIP_TAP" = 1 ]; then
    log "Skipping Homebrew tap cask push (per --skip-tap)."
    log ""
    log "Publish complete (release only)."
    log "  Release: https://github.com/$REPO_SLUG/releases/tag/$TAG"
    exit 0
fi

push_tap "$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"

close_shipped_issues

log ""
log "Publish complete."
log "  Release: https://github.com/$REPO_SLUG/releases/tag/$TAG"
log "  Tap:     https://github.com/$TAP_REPO/blob/HEAD/Casks/sator.rb"
log ""
log "Next:"
log "  - git push origin main (the tag is already on GitHub)"
log "  - On a clean machine: brew update && brew upgrade --cask sator"
