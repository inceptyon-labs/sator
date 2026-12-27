<p align="center">
  <img src="AppShell/AppIcon.iconset/icon_128x128@2x.png" width="140" alt="Sator">
</p>

# Sator

<p>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-blue.svg" alt="License: AGPL-3.0"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-black.svg?logo=apple" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Swift-6-orange.svg?logo=swift" alt="Swift 6">
</p>

A Mac menu bar app that reads and arranges the Home Screen of an iPhone or iPad, over a USB cable or Wi-Fi.

**[sator.inceptyon.io](https://sator.inceptyon.io)** · [Features](https://sator.inceptyon.io/features/) · [Support](https://sator.inceptyon.io/support/) · [Privacy](https://sator.inceptyon.io/privacy/)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/editor-dark.png">
  <img src="docs/images/editor-light.png" alt="Editing a Home Screen: three pages side by side, with Parking and To Delete below and the App Library on the right">
</picture>

- Drag apps, folders, widgets and whole pages around, resize widgets, and leave gaps between apps.
- Sort by name, color, category or most used, or type what you want and let Apple Intelligence draft it on your Mac.
- See every change before it reaches the phone. Sator saves the current layout first and checks the new one afterwards.
- Go back to any earlier layout. Sator keeps a history and can export it each night.
- File new apps by your own rules, and delete the ones you don't use.
- Let Claude, Codex or another MCP client draft changes. Only you can apply them.

Gaps, and picking apps to delete by how much you use them, work on iPhones only so far.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/history-dark.png">
  <img src="docs/images/history-light.png" alt="The history of an iPhone's layouts, with what changed since the one before">
</picture>

The apps in these pictures are made up.

## Requirements

- A Mac with Apple silicon on macOS 26 or later
- An iPhone or iPad on iOS 17 or later

## Install

```sh
brew install --cask inceptyon-labs/tap/sator
```

Or download the DMG from the [latest release](https://github.com/inceptyon-labs/sator/releases/latest). Sator updates itself.

Then connect your iPhone or iPad with a cable, tap **Trust** on it, and open Sator from the menu bar.

## Build from source

You need Xcode and a Rust toolchain (`cargo`).

```sh
Scripts/build-idevice.sh   # once: builds the device library into Vendor/
Scripts/run.sh             # builds, signs and launches .build/Sator.app
swift test
```

Launch it as an app with `Scripts/run.sh`. macOS grants Local Network access per app bundle, and without it Sator can't reach a device over Wi-Fi.

## Price

The released app is free to read, edit and keep the history of a Home Screen. A license ($14.99 once, for 3 Macs) unlocks Apply: writing a layout to the device, and deleting apps from it. Undoing the last Apply is always free. An app you build from this repository needs no license.

[Polar](https://polar.sh) sells the licenses. Activating one sends it the key and your Mac's name, and Sator then checks the key once a day. Without a connection the license keeps working.

## Privacy

Layouts, history and drafts stay on your Mac unless you export them or let an AI client read them. For anything that uses App Store categories, such as sorting by category, Sator sends the ids of those apps and your region to Apple's App Store lookup. It keeps the answers, so it doesn't ask about the same app again.

## Wi-Fi

To use Wi-Fi, connect the device with a cable once and choose **Pair for Wi-Fi** from the menu. After that, Sator finds it on the network with no cable. It also works through Finder's "Show this iPhone when on Wi-Fi".

## AI clients (MCP)

Claude, Codex and other MCP clients can read your Home Screens and their history, and edit a draft in Sator. Only you can apply a draft to the phone, from Sator's window.

Turn on **Settings ▸ Allow AI clients**, then add the server. For Claude Code:

```sh
claude mcp add --scope user sator -- /Applications/Sator.app/Contents/MacOS/sator-mcp
```

Other clients run the same `sator-mcp` as a local (stdio) server. Installed with Homebrew, it's also on your PATH as `sator-mcp`. It starts Sator if it isn't running. A client sends what it reads, icons included, to its AI provider.

## How it works

Sator talks to the device's SpringBoard and installation services through [idevice](https://github.com/jkcoxson/idevice), the same private protocols Finder and Xcode use. No jailbreak or app on the phone is needed. Apple doesn't document these services, so an iOS update can change them.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for setup and tests, [Scripts/release/README.md](Scripts/release/README.md) for making a release, and [SECURITY.md](SECURITY.md) to report a vulnerability. Changes are listed in the [changelog](CHANGELOG.md).

## License

[AGPL-3.0](LICENSE). The licenses of idevice, its Rust crates and Sparkle are in the app, in `Contents/Resources/ThirdPartyNotices.txt`.
