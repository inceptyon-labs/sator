# Security Policy

Sator reads and writes the Home Screen of paired iPhones and iPads, keeps Wi-Fi pairing keys in the Keychain, and can delete apps.

## Supported versions

Only the latest release gets security fixes.

## Reporting a vulnerability

Report it privately through [GitHub's private vulnerability reporting](https://github.com/inceptyon-labs/sator/security/advisories/new), not in a public issue. Include the steps to reproduce it, the version or commit, and what it lets someone do.

Expect a first reply within a week.

## In scope

- An AI client applying a layout, deleting an app, or reading anything while **Allow AI clients** is off
- Pairing keys leaving the Keychain, or showing up in files or logs
- Sator connecting to a device it isn't paired with
- A layout file or another process on the Mac causing a write to a device without the user clicking Apply

Bugs in Apple's device services or in [idevice](https://github.com/jkcoxson/idevice) itself belong with them.
