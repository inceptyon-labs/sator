#!/usr/bin/env bash
# render-cask.sh — emit a Homebrew Cask for the current Sator release.
#
# Usage: render-cask.sh --version 0.2.0 --sha256 abc... --repo owner/repo
#
# Output (stdout): a `Casks/sator.rb` ready to commit into the tap.
# Convention matches inceptyon-labs/homebrew-tap's `freeport` cask:
# DMG hosted on the project repo's GitHub Releases; cask URL points
# at `${repo}/releases/download/v#{version}/...`; livecheck uses
# `:github_latest`. Sparkle is the in-app update mechanism, so the
# Homebrew install/upgrade surface only needs to track latest.

set -euo pipefail

VERSION=""
SHA256=""
REPO=""

while [ $# -gt 0 ]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --sha256)  SHA256="$2";  shift 2 ;;
        --repo)    REPO="$2";    shift 2 ;;
        *) printf 'render-cask.sh: unknown flag: %s\n' "$1" >&2; exit 2 ;;
    esac
done

[ -n "$VERSION" ] || { echo 'render-cask.sh: --version required' >&2; exit 2; }
[ -n "$SHA256"  ] || { echo 'render-cask.sh: --sha256 required'  >&2; exit 2; }
[ -n "$REPO"    ] || { echo 'render-cask.sh: --repo required'    >&2; exit 2; }

cat <<EOF
cask "sator" do
  version "${VERSION}"
  sha256 "${SHA256}"

  url "https://github.com/${REPO}/releases/download/v#{version}/Sator-#{version}.dmg"
  name "Sator"
  desc "Menu bar app to read and arrange the iPhone and iPad Home Screen"
  homepage "https://github.com/${REPO}"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on macos: ">= :tahoe"
  depends_on arch: :arm64

  app "Sator.app"
  binary "#{appdir}/Sator.app/Contents/MacOS/sator-mcp"

  zap trash: [
    "~/Library/Application Support/Sator",
    "~/Library/Caches/com.inceptyon.sator",
    "~/Library/Preferences/com.inceptyon.sator.plist",
    "~/Library/Saved Application State/com.inceptyon.sator.savedState",
  ]
end
EOF
