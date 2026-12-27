#!/usr/bin/env bash
# Scripts/release-interactive.sh: cut a release by answering a few questions.
#
#   1. Checks the tools, the branch and .env.release, and that the GitHub repo is public.
#   2. Asks for the version: patch, minor, major or custom.
#   3. Offers to commit whatever is uncommitted, then runs the tests.
#   4. Has Claude rewrite what's under [Unreleased] in CHANGELOG.md (Scripts/release/polish-notes.sh),
#      shows it to accept, edit or undo, and moves it under "## [X.Y.Z] - DATE". Those are the
#      release notes.
#   5. Commits that, tags it vX.Y.Z and offers to push the branch.
#   6. Runs Scripts/publish.sh: build, sign, notarize, GitHub Release, website, Homebrew cask.
#
# If it stops after tagging, run it again on the same commit: it offers to continue that release.
#
# There are no betas: publish.sh makes every release the latest one, so a beta would reach everyone.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

CHANGELOG="CHANGELOG.md"
TEST_LOG=".build/release-tests.log"

# ----- Output helpers -------------------------------------------------------

if [ -t 1 ] && [ "${TERM:-}" != "dumb" ]; then
    BOLD=$'\033[1m'; DIM=$'\033[2m'; CYAN=$'\033[0;36m'; GREEN=$'\033[0;32m'
    YELLOW=$'\033[1;33m'; RED=$'\033[0;31m'; NC=$'\033[0m'
else
    BOLD=""; DIM=""; CYAN=""; GREEN=""; YELLOW=""; RED=""; NC=""
fi

log()  { printf '%s==>%s %s\n' "$CYAN" "$NC" "$*"; }
ok()   { printf '%s✓%s %s\n' "$GREEN" "$NC" "$*"; }
warn() { printf '%swarn:%s %s\n' "$YELLOW" "$NC" "$*" >&2; }
die()  { printf '%serror:%s %s\n' "$RED" "$NC" "$*" >&2; exit 1; }

# ask "Prompt": put the typed line in REPLY. Without a terminal to answer, stop.
ask() {
    printf '%s ' "$1"
    IFS= read -r REPLY || { printf '\n'; die "no answer; run this in a terminal"; }
}

# ask_yn "Prompt" y|n: the second argument is what Enter means.
ask_yn() {
    local hint="[y/N]"
    [ "$2" = y ] && hint="[Y/n]"
    ask "$1 $hint"
    case "${REPLY:-$2}" in
        y|Y|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

# ----- Steps ----------------------------------------------------------------

run_tests() {
    log "running the tests..."
    mkdir -p "$(dirname "$TEST_LOG")"
    if ! swift test > "$TEST_LOG" 2>&1; then
        grep -E '✘|error:' "$TEST_LOG" | head -20 >&2 || true
        die "the tests failed, so nothing was released. Full log: $TEST_LOG"
    fi
    ok "tests passed"
}

# What's under [Unreleased], without blank lines around it.
unreleased_notes() {
    local notes
    notes="$(awk '
        /^## / { if (found) exit; found = /^## \[Unreleased\]/; next }
        found && (started || NF) { started = 1; print }
    ' "$CHANGELOG")"
    printf '%s' "$notes"
}

# Notes need a line that isn't blank or a heading, or publish.sh refuses them.
has_notes() { grep -qE '^[^#[:space:]]|^[[:space:]]+[^[:space:]]' <<< "$1"; }

# Replaces what's under [Unreleased].
write_unreleased() {
    local tmp
    tmp="$(mktemp)"
    printf '%s\n' "$1" > "$tmp.notes"
    awk -v notes="$tmp.notes" '
        skipping && /^## / { print ""; skipping = 0 }
        !skipping { print }
        /^## \[Unreleased\]/ && !done {
            print ""
            while ((getline line < notes) > 0) print line
            skipping = 1; done = 1
        }
    ' "$CHANGELOG" > "$tmp"
    cat "$tmp" > "$CHANGELOG"
    rm -f "$tmp" "$tmp.notes"
}

# Leaves [Unreleased] empty and puts what was under it under the version.
move_unreleased() {
    local tmp
    tmp="$(mktemp)"
    awk -v heading="## [$1] - $(date +%Y-%m-%d)" '
        { print }
        /^## \[Unreleased\]/ && !done { print ""; print heading; done = 1 }
    ' "$CHANGELOG" > "$tmp"
    cat "$tmp" > "$CHANGELOG"
    rm -f "$tmp"
}

# The tree is clean when this starts, so git still has the notes from before Claude's rewrite.
review_notes() {
    local notes editor
    log "having Claude write the release notes..."
    if notes="$("$REPO_ROOT/Scripts/release/polish-notes.sh" "$CURRENT_TAG" <<< "$(unreleased_notes)")" \
        && has_notes "$notes"; then
        write_unreleased "$notes"
    else
        warn "Claude didn't write them; here is the changelog as it is"
    fi
    while true; do
        notes="$(unreleased_notes)"
        printf '\n%s----- %s release notes -----%s\n\n' "$DIM" "$1" "$NC"
        if has_notes "$notes"; then
            printf '%s\n' "$notes"
        else
            printf 'Nothing is under [Unreleased] in %s. Commits since %s:\n\n' "$CHANGELOG" "${CURRENT_TAG:-the start}"
            git log --format='- %s' "${CURRENT_TAG:+$CURRENT_TAG..}HEAD"
        fi
        printf '\n  %s1)%s Accept\n  %s2)%s Edit %s\n  %s3)%s Go back to the notes as you wrote them\n  %s4)%s Cancel\n\n' \
            "$CYAN" "$NC" "$CYAN" "$NC" "$CHANGELOG" "$CYAN" "$NC" "$CYAN" "$NC"
        ask "Choice [1-4]:"
        case "$REPLY" in
            1)  has_notes "$notes" && return 0
                warn "write the notes under [Unreleased] first" ;;
            2)  editor="$(git var GIT_EDITOR 2>/dev/null || echo vi)"
                sh -c "$editor \"\$1\"" editor "$CHANGELOG" || warn "the editor failed: $editor" ;;
            3)  git checkout -q -- "$CHANGELOG" ;;
            4)  die "release cancelled. These notes are still in $CHANGELOG; to go back to yours: git checkout $CHANGELOG" ;;
            *)  warn "enter 1, 2, 3 or 4" ;;
        esac
    done
}

# Prints "true" for a draft, "false" for a published release, nothing if there's neither.
release_is_draft() {
    gh release view "$1" --repo "$REPO_SLUG" --json isDraft --jq .isDraft 2>/dev/null || true
}

# ----- Preflight ------------------------------------------------------------

for tool in git gh swift; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool not found. See Scripts/release/README.md."
done
gh auth status >/dev/null 2>&1 || die "gh isn't signed in. Run: gh auth login"
[ -f .env.release ] || [ -n "${SIGNING_IDENTITY:-}" ] \
    || die "no .env.release. See One-time setup in Scripts/release/README.md."
grep -q '^## \[Unreleased\]' "$CHANGELOG" || die "$CHANGELOG has no '## [Unreleased]' heading"

REPO_INFO="$(gh repo view --json nameWithOwner,visibility --jq '.nameWithOwner + " " + .visibility')" \
    || die "can't read the GitHub repo"
REPO_SLUG="${REPO_INFO% *}"
[ "${REPO_INFO#* }" = PUBLIC ] \
    || die "$REPO_SLUG isn't public, so nobody could download the release and the Homebrew install would fail. Make it public first."

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[ "$BRANCH" = main ] || die "releases come from main, and this is '$BRANCH'"
git fetch -q origin "$BRANCH" || die "can't fetch origin/$BRANCH"
BEHIND="$(git rev-list --count HEAD..FETCH_HEAD)"
[ "$BEHIND" = 0 ] || die "origin/$BRANCH has $BEHIND commit(s) you don't have. Pull, then run this again."

# ----- Continue an unfinished release, or choose a version ------------------

CURRENT_TAG="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)"
HEAD_TAG="$(git describe --tags --exact-match --match 'v[0-9]*' HEAD 2>/dev/null || true)"

if [ -n "$HEAD_TAG" ]; then
    TAG="$HEAD_TAG"
    DRAFT="$(release_is_draft "$TAG")"
    [ "$DRAFT" != false ] \
        || die "$TAG is already released, and there are no commits since. If only the Homebrew cask is missing, run: Scripts/publish.sh --tap-only"

    warn "$TAG is tagged on this commit but not released"
    ask_yn "Continue releasing $TAG?" y \
        || die "release cancelled. To start over, delete the tag: git tag -d $TAG"
    [ -z "$(git status --porcelain)" ] || die "there are uncommitted changes. Stash them, then run this again."
    if [ "$DRAFT" = true ]; then
        ask_yn "A failed upload left a draft of $TAG on GitHub. Delete it and upload again?" y \
            || die "release cancelled"
        gh release delete "$TAG" --repo "$REPO_SLUG" --yes
    fi
    run_tests
else
    CURRENT="${CURRENT_TAG#v}"
    [[ "${CURRENT:-0.0.0}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] \
        || die "the latest tag, $CURRENT_TAG, isn't vX.Y.Z"
    MAJOR="${BASH_REMATCH[1]}"; MINOR="${BASH_REMATCH[2]}"; PATCH="${BASH_REMATCH[3]}"
    PATCH_VERSION="$MAJOR.$MINOR.$((PATCH + 1))"
    MINOR_VERSION="$MAJOR.$((MINOR + 1)).0"
    MAJOR_VERSION="$((MAJOR + 1)).0.0"

    printf '\n%s%sSator release%s\n' "$BOLD" "$CYAN" "$NC"
    printf '  Latest version: %s\n' "${CURRENT:-none yet}"
    printf '  Repository:     %s\n\n' "$REPO_SLUG"
    printf '  %s1)%s Patch  %s%s%s  (bug fixes)\n'        "$CYAN" "$NC" "$GREEN" "$PATCH_VERSION" "$NC"
    printf '  %s2)%s Minor  %s%s%s  (new features)\n'     "$CYAN" "$NC" "$GREEN" "$MINOR_VERSION" "$NC"
    printf '  %s3)%s Major  %s%s%s  (breaking changes)\n' "$CYAN" "$NC" "$GREEN" "$MAJOR_VERSION" "$NC"
    printf '  %s4)%s Custom\n  %s5)%s Cancel\n\n'         "$CYAN" "$NC" "$CYAN" "$NC"
    ask "Choice [1-5]:"
    case "$REPLY" in
        1) VERSION_NEW="$PATCH_VERSION" ;;
        2) VERSION_NEW="$MINOR_VERSION" ;;
        3) VERSION_NEW="$MAJOR_VERSION" ;;
        4)  ask "Version, such as 0.5.0:"
            VERSION_NEW="$REPLY"
            [[ "$VERSION_NEW" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "not a version like 0.5.0: '$VERSION_NEW'" ;;
        *) log "release cancelled"; exit 0 ;;
    esac
    TAG="v$VERSION_NEW"

    ! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || die "the tag $TAG already exists"
    [ -z "$(git ls-remote --tags origin "refs/tags/$TAG")" ] || die "the tag $TAG already exists on GitHub"
    [ -z "$(release_is_draft "$TAG")" ] || die "GitHub already has a release or draft for $TAG"

    if [ -n "$(git status --porcelain)" ]; then
        printf '\n'
        warn "uncommitted changes:"
        git status --short
        ask_yn "Commit all of them as 'chore: prepare release $VERSION_NEW'?" n \
            || die "commit or stash them, then run this again"
        git add -A
        git commit -q -m "chore: prepare release $VERSION_NEW"
    fi

    printf '\n'
    run_tests

    if grep -qF "## [$VERSION_NEW]" "$CHANGELOG"; then
        log "$CHANGELOG already has notes for $VERSION_NEW; using them"
    else
        review_notes "$VERSION_NEW"
        move_unreleased "$VERSION_NEW"
        git add "$CHANGELOG"
        git commit -q -m "docs: add the $VERSION_NEW release notes"
    fi

    git tag -a "$TAG" -m "Sator $VERSION_NEW"
    ok "tagged $TAG"
fi

# ----- Push and publish -----------------------------------------------------

printf '\n'
printf 'Next: push %s, build, sign and notarize %s, then publish it on GitHub, the website and Homebrew.\n' "$BRANCH" "$TAG"
ask_yn "Release $TAG now?" n \
    || die "stopped. $TAG is only on this Mac. Run this again to continue, or delete the tag: git tag -d $TAG"

git push origin "$BRANCH" || die "the push failed, so nothing was released. Run this again to continue."

if ! "$REPO_ROOT/Scripts/publish.sh"; then
    if [ "$(release_is_draft "$TAG")" = false ]; then
        die "$TAG is on GitHub, but a later step failed. To redo the Homebrew cask, run: Scripts/publish.sh --tap-only"
    fi
    die "$TAG wasn't released. Fix the cause and run this again to continue. If the code needs a fix, delete the tag first: git tag -d $TAG"
fi

printf '\n'
ok "Sator ${TAG#v} released: https://github.com/$REPO_SLUG/releases/tag/$TAG"
printf '  To check it: brew update && brew upgrade --cask sator\n'
