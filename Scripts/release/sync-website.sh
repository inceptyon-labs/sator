#!/usr/bin/env bash
# sync-website.sh: after a release, point the website's download button at it.
#
# Clones $WEBSITE_REPO, runs its scripts/sync-release.mjs, which writes the latest GitHub release to
# src/data/release.json, then commits and pushes that. Cloudflare deploys the push.
#
# Usage: sync-website.sh <version>
#
# It never fails the release that calls it: every problem is printed, and it exits 0.

set -uo pipefail

VERSION="${1:-}"
WEBSITE_REPO="${WEBSITE_REPO:-inceptyon-labs/sator-website}"
DATA="src/data/release.json"

say() { printf 'website: %s\n' "$*" >&2; }
give_up() {
    say "$1. The site still offers the old version. In a checkout of $WEBSITE_REPO, run: npm run sync-release, then commit and push"
    exit 0
}

[ -n "$VERSION" ] || { say "usage: sync-website.sh <version>"; exit 0; }
command -v node >/dev/null 2>&1 || give_up "node isn't installed"

DIR="$(mktemp -d -t sator-website-XXXXXX)" || give_up "couldn't make a temporary folder"
trap 'rm -rf "$DIR"' EXIT
gh repo clone "$WEBSITE_REPO" "$DIR" -- --depth 1 --quiet >/dev/null || give_up "couldn't clone $WEBSITE_REPO"
cd "$DIR" || give_up "couldn't open the clone"

# GitHub can take a few seconds to call a new release the latest one.
FOUND=""
for attempt in 1 2 3 4 5 6; do
    [ "$attempt" = 1 ] || sleep "${SYNC_WAIT:-5}"
    node scripts/sync-release.mjs >/dev/null || continue
    FOUND="$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).version' "$DATA")"
    [ "$FOUND" = "$VERSION" ] && break
done
[ "$FOUND" = "$VERSION" ] || give_up "GitHub's latest release is ${FOUND:-unknown}, not $VERSION"

if git diff --quiet -- "$DATA"; then
    say "already offers $VERSION"
    exit 0
fi
git commit -q -m "chore: offer Sator $VERSION" -- "$DATA" || give_up "couldn't commit"
git push -q origin HEAD || give_up "couldn't push"
say "now offers $VERSION, once Cloudflare deploys it (about a minute)"
