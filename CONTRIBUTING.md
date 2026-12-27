# Contributing

This project follows a [Code of Conduct](CODE_OF_CONDUCT.md).

## Development setup

You need a Mac with Apple silicon on macOS 26 or later, Xcode, and a Rust toolchain (`cargo`).

```sh
git config core.hooksPath .githooks   # once per clone: runs gitleaks on every commit
brew install gitleaks
Scripts/build-idevice.sh              # once: builds the device library into Vendor/
Scripts/run.sh                        # builds, signs and launches the app
```

Run the app with `Scripts/run.sh`, not `swift run`: macOS grants Local Network access per app bundle, and without it Sator can't reach a device over Wi-Fi. The script signs with your Apple Development identity so the grant survives rebuilds.

## Tests

```sh
swift test
```

The tests need no device. Test fixtures come from real phones, so replace third-party bundle ids, app names, folder names and web clip URLs before adding one.

## Changes that write to a device

Read [docs/write-rules.md](docs/write-rules.md) first. A wrong write can move every app in the App Library onto Home Screen pages. Try the change on a real device, and say in the pull request which model, iOS version and connection you used.

## Pull requests

- One change per pull request.
- Commit messages follow [Conventional Commits](https://www.conventionalcommits.org), such as `fix: keep gaps when a page moves`. Name the issue in the body: `Fixes #12`.

## Releases

[Scripts/release/README.md](Scripts/release/README.md) covers cutting a release, and withdrawing one.

## Reporting issues

Use the issue templates. For security problems, see [SECURITY.md](SECURITY.md).
