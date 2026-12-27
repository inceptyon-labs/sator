# Sator — agent notes

## Build & test
- `swift build` needs `Vendor/CIDevice.xcframework` (gitignored). Build it with `Scripts/build-idevice.sh`, which takes about 40 s and needs cargo; `--clean` rebuilds from scratch.
- Run the app with `Scripts/run.sh`, not `swift run` or the bare binary:
  - Local Network access is granted per app bundle, so an unbundled process gets EHOSTUNREACH over Wi-Fi.
  - Under Orca, each CLI process is its own responsible process, so the terminal's grant doesn't carry over.
  - `run.sh` signs with the Apple Development identity so the grant survives rebuilds.
- Read logs with `/usr/bin/log show --predicate 'subsystem == "com.inceptyon.sator"' --last 5m --info`. In zsh, plain `log` is a builtin: it prints nothing and fails silently.
- `swift test` covers LayoutEngine against `Tests/LayoutEngineTests/Fixtures`, and the app's drafts, Apply, deletions and MCP tools against a fake phone. Tests never touch a device, the Keychain, `UserDefaults.standard` or `~/Library`.
- Snapshots and their SwiftData index, which also holds each snapshot's gaps (reads can't show them), live in `~/Library/Application Support/Sator`, with the new-app inbox and the installed apps known per device in `inbox.plist`, and each device's grid metrics in `Grids`. Icons and wallpaper previews are cached in `~/Library/Caches/com.inceptyon.sator/<udid>`, and App Store categories in `categories.plist` beside them.

## Invariants
- Every Home Screen write follows `docs/write-rules.md`.
  - The biggest one: setIconState must carry `ignored`, which lists every installed User and System app that isn't placed. Without it, iOS moves App Library apps onto pages; that happened once, putting 92 apps on pages.
  - SpringBoard closes the connection after a write, so read back on a new connection.
- Never connect to a `_remotepairing._tcp` service unless `DeviceConnection.pairing(_:matchesService:authTags:)` matches a stored pairing. Connecting with the wrong record starts pairing setup, which shows a prompt on that device, and other people's devices can be on the network.
- A matching authTag proves nothing, since anyone on the LAN can replay it. A Wi-Fi connection needs a pairing record with the device's key (`DeviceConnection.canVerifyDevice`), and `peer_auth.rs` in `upstream-fixes.patch` checks the device's signature against it. Over usbmuxd (USB and Wi-Fi sync), `sni.rs` in the same patch accepts only the pairing record's device certificate, and over Wi-Fi sync a service the device offers without TLS is refused (over USB, iOS offers the installation proxy that way). Read lockdown values only after `lockdownd_start_session`, which does that check. Never fall back to a connection without that check.
- idevice FFI calls block, and a Wi-Fi connect with retries can take over 10 s. Keep them inside `DeviceSession`, which runs on its own serial queue. Never call them on the main actor or the shared concurrency pool.
- Wi-Fi pairing records contain a private key. They live only in the Keychain (`PairingStore`), never in files or logs.
- SpringBoard's "wallpaper" is a render of page 1: icons, widgets and their content (calendar events and the like). Keep it out of the repo and logs.
- Test fixtures come from a real phone. Anonymize third-party bundle ids, app names, folder names and web clip URLs before adding one, because the repo will be public.
- MCP tools edit only through the same `AppModel` and `Draft` functions as the window, and never apply: `review_changes` and `restore_snapshot` open the list of changes for the user to apply.
- Deleting an app also deletes its data, and nothing can bring that back. Apps in To Delete are uninstalled only after the user confirms the dialog Apply shows, and only once the layout write has read back as sent (or no write was needed). Never test a deletion on an app the user hasn't named. The on-device model has no part in it: only a request that matches `DeletionRequest` as a whole puts apps in To Delete, picked by `AppUsage.history`, which refuses unless the history matches that iPhone (the only one here with its iOS build, and its recent apps are installed) and has no gaps.
- Sort by most used and Arrange with Apple Intelligence read the phone's app-use history from `~/Library/Biome` (Full Disk Access). It is private: use it in memory only, and never store, log or commit app names or counts from it, send them anywhere (an App Store lookup of only the most used apps does), or offer them to MCP clients.
- Release builds need a license to apply (`SATOR_LICENSING=1`, set in `Scripts/release/build.sh`); any other build is unlocked. `ApplyWorkflow.confirm` is the one gate, so every write and deletion has to go through it. To see the licensed app, run `SATOR_LICENSING=1 Scripts/run.sh`.
- Only Polar's `ResourceNotFound` ends a license. Polar removes API versions after about nine months and then answers a bare 404, so any other failure has to leave the license alone, and requests name no version.
- Item dictionaries from SpringBoard are moved as-is, never rebuilt from parsed fields (`Item.raw`). A write of an unchanged layout must read back identical.

## Workflows
- A commit that fixes a GitHub issue names it in the body (`Fixes #12`, or `Refs #12` to leave it open until the release). `Scripts/publish.sh` then comments on the issue with the version.
- FFI additions: `Scripts/idevice/<name>.rs` is appended to idevice's `ffi/src/<name>.rs` on every `build-idevice.sh` run. Fixes to idevice's own code go in `Scripts/idevice/upstream-fixes.patch`, and crate updates it hasn't made yet in `cargo-lock.patch`; both are applied first. Edit them there; `Vendor/` is regenerated.
- Release: `Scripts/release-interactive.sh` asks for the version, has Claude rewrite the notes under `[Unreleased]`, tags and runs `publish.sh`. `Scripts/release.sh` builds, signs, notarizes and packages the DMG; `Scripts/publish.sh` creates the GitHub release and updates the website's download link and the tap cask. Settings go in a gitignored `.env.release`; `.env.release.example` lists them, and `Scripts/release/README.md` has the details.
- Device writes touch a real phone. Back up the current layout first, and say what will change before doing it.

## Architecture diagram

`docs/architecture.json` is the Archify spec for the system overview
(the app, the `sator-mcp` helper, the path from a draft through Apply to the
phone, the license and AI-client gates, Polar and the Keychain), with
file:line sources pinned to a commit. If a change adds, removes, or rewires a
top-level component, external service or trust boundary, update the spec after
committing it: re-pin `meta.repository.revision` to that commit, fix the
affected nodes, edges, and sources, re-render with the `archify` skill
(`finalize ... --repo-root .`), and commit the spec. Internal refactors and
shifted line numbers don't need it. Rendered HTML goes in `.archify/`
(gitignored).
