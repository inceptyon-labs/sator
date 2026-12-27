---
name: Bug report
about: Something isn't working as expected
title: ''
labels: bug
assignees: ''
---

## What happened?

## What did you expect?

## Steps to reproduce

1.
2.
3.

## Environment

- Sator version or commit:
- macOS version:
- Device and iOS version:
- Connection: USB / Wi-Fi sync (Finder) / Wi-Fi pairing
- If a layout didn't apply: does the Home Screen look the way it did before?

## Logs

```sh
/usr/bin/log show --predicate 'subsystem == "com.inceptyon.sator"' --last 10m --info
```

If Sator crashed, attach its newest report from `~/Library/Logs/DiagnosticReports` (`Sator-….ips`). In Finder, choose Go > Go to Folder to get there.

Logs include your device's identifier (UDID), and can include app bundle ids. Remove what you don't want public. Don't attach layout files or screenshots that show apps or widgets you'd rather keep private.
