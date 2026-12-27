#!/usr/bin/env bash
# polish-notes.sh: have Claude turn the changelog notes into release notes people can read.
#
# Usage: polish-notes.sh <previous tag, or ""> < notes
#
# stdin is what's under [Unreleased] in CHANGELOG.md, and may be empty. Claude also gets the commits
# since the previous tag. Prints the notes, without the version heading. Fails if Claude isn't
# installed or doesn't answer. Claude runs with no tools, so text in a commit can't make it do anything.
#
# Env: RELEASE_NOTES_MODEL (default: sonnet)

set -euo pipefail

SINCE="${1:-}"
NOTES="$(cat)"
command -v claude >/dev/null 2>&1 || { echo "claude isn't installed" >&2; exit 1; }

if [ -n "$SINCE" ]; then
    CONTEXT="These are the changes since $SINCE."
else
    CONTEXT="This is the first public release, so nobody has used an earlier version. Everything goes under ### Added, and anything that only matters to someone updating is left out."
fi

PROMPT="Write the release notes for Sator, a Mac menu bar app that arranges an iPhone's or iPad's Home Screen. The people who use the app read them in its update window and on GitHub. $CONTEXT

Rules:
- Use ### Added, ### Changed, ### Fixed and ### Security, in that order, and only the ones that have entries.
- Each entry is a bullet: a short bold name for the change, then one or two short sentences on what the user can do now or what no longer goes wrong. Example: '- **Undo the last Apply.** Put the previous layout back with one click, without a license.'
- Put what matters most to users first. Merge related changes, and split an entry that covers several things.
- Plain words. No marketing, no em dashes, no technical terms a user wouldn't know.
- Keep every limit, price, warning and step the user has to take. State only what the notes or commits say.
- Leave out commits users won't notice: refactoring, tests, docs, build and CI.
- Print only the Markdown, starting with a ### heading. No version heading, introduction or code fence.

=== Changelog notes, written by the developer ===
${NOTES:-(none)}

=== Commits ===
$(git log --format='- %s%n%b' "${SINCE:+$SINCE..}HEAD")"

OUT="$(claude -p --safe-mode --tools "" --no-session-persistence \
    --model "${RELEASE_NOTES_MODEL:-sonnet}" <<< "$PROMPT")"

# Anything before the first heading is chat, and a "## " heading would end the version's section early.
OUT="$(awk '/^### / { started = 1 } started && !/^```/ && !/^## /' <<< "$OUT")"
[ -n "$OUT" ] || { echo "Claude's answer had no release notes in it" >&2; exit 1; }
printf '%s\n' "$OUT"
