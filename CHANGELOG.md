# Changelog

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Reads an iPhone's or iPad's Home Screen over USB, Finder's Wi-Fi sync, or Wi-Fi after pairing once with a cable.
- History: every changed layout is saved, shows what changed, and can be restored, exported or imported.
- Draws iPhone and iPad Home Screens page by page, with what changed marked on them.
- An editor for iPhone and iPad layouts: drag apps, folders, widgets and pages, place App Library apps from their menu, resize widgets, leave gaps (iPhone only), sort by name, color, category or most used, and make folders by App Store category or with Apple Intelligence.
- Arrange with Apple Intelligence: say where you want apps, such as "most used apps on the first 2 pages and the rest in folders". It runs on the Mac and makes a draft to review. "Delete my 20 least used apps" puts them in To Delete, where nothing is deleted until you apply and confirm.
- Apply shows the list of changes, saves the current layout first, and reads the new one back.
- Deletes apps from the phone, after asking.
- Background checks, a list of new apps with filing rules, and a nightly export of each device's layout.
- A license for Apply in the released app, bought once for 3 Macs. Everything else is free, and so is undoing the last Apply. Builds from source need none.
- An MCP server, off by default, so AI clients can read layouts and edit a draft. Only the user can apply it.
- Over Wi-Fi and Wi-Fi sync, checks that the device answering is the one that was paired. Devices paired for Wi-Fi before this need pairing once more with the cable.
