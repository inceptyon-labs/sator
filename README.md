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

Status: early development. It reads an iPhone's or iPad's Home Screen and keeps its history, and you can rearrange it, resize widgets, delete apps, and apply the result. In the background it checks each connected device, lists new apps for filing, and can export the layouts each night. Gaps and picking apps to delete by how much you use them work on iPhones only so far.

## Requirements

- A Mac with Apple silicon on macOS 26 or later
- An iPhone or iPad on iOS 17 or later
- To build: Xcode and a Rust toolchain (`cargo`)

## Build and run

```sh
Scripts/build-idevice.sh   # once: builds the device library into Vendor/
Scripts/run.sh             # builds, signs and launches .build/Sator.app
swift test
```

Launch it as an app with `Scripts/run.sh`. macOS grants Local Network access per app bundle, and without it Sator can't reach a device over Wi-Fi.

## Price

The released app is free to read, edit and keep the history of a Home Screen. A license ($14.99 once, for 3 Macs) unlocks Apply: writing a layout to the device, and deleting apps from it. Undoing the last Apply is always free. An app you build from this repository needs no license.

[Polar](https://polar.sh) sells the licenses. Activating one sends it the key and your Mac's name, and Sator then checks the key once a day. Without a connection the license keeps working.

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
