# Release pipeline

Produces a signed, notarized, stapled `Sator-<version>.dmg` from the SPM
sources. To cut a release, run `Scripts/release-interactive.sh`. It runs
`Scripts/publish.sh`, which builds with `Scripts/release.sh`, publishes to
GitHub Releases and the Homebrew tap, and updates the website's download link. For daily development use `Scripts/run.sh`.

## One-time setup

1. **Provision a `Developer ID Application` cert** (team `3T877KDT79`) in the
   login Keychain. Verify with:

   ```sh
   security find-identity -v -p codesigning
   ```

2. **Store notarytool credentials** in a keychain profile:

   ```sh
   xcrun notarytool store-credentials "sator-notary" \
     --apple-id you@example.com \
     --team-id 3T877KDT79 \
     --password <app-specific-password>
   ```

3. **Create `.env.release`** from the template and lock it down:

   ```sh
   cp .env.release.example .env.release
   chmod 600 .env.release
   ```

   Set `SIGNING_IDENTITY`, `NOTARY_PROFILE` and `SPARKLE_PUBLIC_ED_KEY`. The
   pipeline refuses to source `.env.release` unless it is mode `0600`, because
   it is sourced as shell code. The file is gitignored.

4. **Generate Sparkle EdDSA keys** once on the release machine:

   ```sh
   swift package resolve
   .build/artifacts/sparkle/Sparkle/bin/generate_keys
   ```

   Put the printed public key in `SPARKLE_PUBLIC_ED_KEY`. The private key stays
   in Keychain (or `SPARKLE_ED_KEY_FILE` in CI); never commit it.

5. **Optional:** `brew install create-dmg` for the drag-to-Applications layout
   (otherwise `hdiutil` is used), and `cmark` or `pandoc` to render HTML
   release notes. `gh` is required for `publish.sh`.

## Cutting a release

```sh
./Scripts/release-interactive.sh
```

It asks for the version and runs the tests. Claude then rewrites what's under
`## [Unreleased]` in `CHANGELOG.md`, using the commits too, and you accept it, edit
it or go back to your own. The script moves the notes under the new version, commits
and tags them, and after one last question pushes `main` and runs `publish.sh`. If it stops
after tagging, run it again on the same commit to continue. It refuses while the
GitHub repo is private, since nobody could download the release.

There are no betas: every release becomes the latest one, which is what Sparkle and
Homebrew offer to everyone.

To do it by hand, put what's under `## [Unreleased]` under a new heading such as
`## [0.1.0] - 2026-12-31`, and commit it. That section becomes the release notes,
and the release stops without it. Then:

```sh
git tag v0.1.0
./Scripts/publish.sh        # build, sign, notarize, GitHub Release, website, tap cask
./Scripts/release.sh        # or just the build, into dist/
```

`publish.sh` builds in a clean worktree at the tag, so `Vendor/` is rebuilt
there by `Scripts/build-idevice.sh`. Flags: `--skip-tap`, `--skip-release`,
`--dry-run`, `--allow-dirty`, `--tap-only`.

Outputs in `dist/`:

- `Sator.app`: signed, notarized, stapled
- `Sator-0.1.0.dmg`: stapled
- `sparkle-updates/appcast.xml`: signed appcast, staged DMG and release notes

`release.sh` flags: `--snapshot` (untagged HEAD, version `0.0.0`, DMG named `Sator-0.0.0-<sha>.dmg`),
`--dry-run` (log commands, execute none of the destructive ones), `--allow-dirty`,
`--ci` (non-interactive, removes `dist/`).

## Withdrawing a release

Sparkle reads the appcast of the release GitHub marks as latest, so taking a bad
release out of that place stops it from being offered. With v0.2.0 bad and v0.1.0 good:

```sh
gh release edit v0.2.0 --repo inceptyon-labs/sator --prerelease
gh release edit v0.1.0 --repo inceptyon-labs/sator --latest
curl -sL https://github.com/inceptyon-labs/sator/releases/latest/download/appcast.xml | grep shortVersion
```

The last command should print 0.1.0. Then put the cask back from a checkout of the
good tag:

```sh
git worktree add ../sator-0.1.0 v0.1.0
cp -p .env.release ../sator-0.1.0/
(cd ../sator-0.1.0 && ./Scripts/publish.sh --tap-only)
git worktree remove --force ../sator-0.1.0
```

If there's no earlier release, mark the bad one as a prerelease and delete
`Casks/sator.rb` from the tap instead.

Neither step changes a Mac that already has the bad version, because Sparkle only
moves to a higher build. Release the fix as a new version (v0.2.1), from a commit
after the bad tag: the build number is the commit count, so it has to go up.

## Variables

| Variable | Default | Notes |
|---|---|---|
| `SIGNING_IDENTITY` | none | Required for real runs. |
| `NOTARY_PROFILE` | none | Or `NOTARY_API_KEY_PATH` + `NOTARY_API_KEY_ID` + `NOTARY_API_ISSUER_ID`. |
| `SPARKLE_PUBLIC_ED_KEY` | none | Required for real runs. |
| `TEAM_ID` | `3T877KDT79` | |
| `BUNDLE_ID` | `com.inceptyon.sator` | |
| `SPARKLE_FEED_URL` | `https://github.com/inceptyon-labs/sator/releases/latest/download/appcast.xml` | Must be HTTPS. |
| `MACOS_MIN_VERSION` | `26.0` | |
| `SPARKLE_ED_KEY_FILE`, `SPARKLE_KEY_ACCOUNT`, `SPARKLE_DOWNLOAD_URL_PREFIX` | unset | `generate_appcast` hooks. The prefix defaults to the tag's release download URL. |
| `TAP_REPO` | `inceptyon-labs/homebrew-tap` | `publish.sh` only. |
| `WEBSITE_REPO` | `inceptyon-labs/sator-website` | `publish.sh` only. |
| `SATOR_SKIP_SMOKE_TEST`, `SATOR_SMOKE_TIMEOUT` | unset, `8` | Smoke-test controls. |

## Pipeline stages

Each stage is a script under `Scripts/release/` and can be run standalone
after the preceding stages have succeeded:

| Stage | Script | What it does |
|---|---|---|
| Environment | `_env.sh` | Resolves VERSION, paths, identities; sourced. |
| Build | `build.sh` | Runs `Scripts/build-idevice.sh` if `Vendor/CIDevice.xcframework` or `Vendor/idevice-licenses.txt` is missing, then `swift build -c release --arch arm64`. |
| Assemble | `assemble-app.sh` | Lays out `dist/Sator.app`: Info.plist, executable, Sparkle.framework, icon. Also used by `run.sh`. |
| Sign | `sign.sh` | Strips the executable, signs Sparkle's helpers and nested bundles, then the app with hardened runtime. |
| Smoke test | `smoke-test.sh` | Launches the signed app for a few seconds; fails the release on a startup crash. |
| Notarize (app) | `notarize.sh $APP_BUNDLE` | ditto-zip, submit, wait, staple. |
| DMG | `dmg.sh` | `create-dmg` or `hdiutil`, via a staging directory. |
| Notarize (DMG) | `notarize.sh $DMG_PATH` | Submit, wait, staple. |
| Verify | inline in `release.sh` | `spctl --assess` on the app and the DMG. |
| Appcast | `appcast.sh` | Stages the DMG and notes, runs Sparkle `generate_appcast`. |

`render-cask.sh` writes `Casks/sator.rb` for `publish.sh`, `sync-website.sh` puts the
new version and download link on the website, and `polish-notes.sh` has Claude rewrite
the release notes for `release-interactive.sh`. A website problem never fails a release;
the script prints what to run instead.

The app and the DMG are notarized separately because stapling only works on the
exact artifact that was submitted. Apple caches by hash, so the second
submission is fast.

## Icon

`AppShell/AppIcon.iconset/` holds the real artwork (PNGs from 64 to 1024 px).
macOS draws 16 and 32 px images on a gray tile, so there are none; it scales the
larger ones down instead.
While it is absent, `assemble-app.sh` generates a placeholder with
`gen-placeholder-icon.swift`.

## Troubleshooting

- **`SIGNING_IDENTITY not found in keychain`**: copy the exact string from
  `security find-identity -v -p codesigning` into `.env.release`.
- **`notarytool submit` failed**: the script prints the submission ID and the
  `notarytool log` command. Usual causes are a missing hardened-runtime flag, an
  unsigned nested helper, or a stray `get-task-allow` entitlement.
- **`stapler staple` failed**: the ticket is not issued yet; re-run
  `notarize.sh` after a minute.
- **`spctl` rejects the app**: inspect with
  `codesign -dv --verbose=4 dist/Sator.app` and
  `xcrun stapler validate dist/Sator.app`.

## Fresh-install smoke (manual)

On a clean account: download the DMG through a browser, drag the app to
`/Applications`, launch. Expect no quarantine or "unidentified developer"
dialog and a Local Network permission prompt on first device access.
