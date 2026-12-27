# Changelog

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.4] - 2026-12-27

### Added

- **Settings button in the toolbar.** You can now open Settings straight from the window's toolbar.

### Changed

- **Import and Export moved to the File menu.** They are no longer in the toolbar, so use the File menu to import or export.

## [0.1.3] - 2026-12-27

### Added

- **Update Sator from Settings.** See your version and when Sator last looked for updates, and check for them or install one. Check for Updates is also in the Sator menu.
- **Turn off automatic update checks.** A new switch in Settings lets you stop them.

### Changed

- **Easier-to-scan Settings.** Each explanation now sits below what it's about, and the rules for new apps show where the apps go.
- **Simpler nightly export.** It's now a single switch.
- **Copy confirmation.** Copy now tells you when it has copied.

### Fixed

- **Hidden parts of iOS stay out of your layout.** Items such as Web, Field Test and the Apple TV remote are no longer offered in the App Library or placed on pages. Sator also says why they can't be deleted.

## [0.1.2] - 2026-12-27

### Fixed

- **Updates are easier to notice.** When Sator finds an update in the background, the menu and its icon now say so. Before, the update window opened behind other apps, where it was easy to miss.
- **iPads stay iPads.** An iPad is no longer drawn as an iPhone after Sator's caches are cleared, because its screen size is now kept with your snapshots.

## [0.1.1] - 2026-12-27

### Changed

- **A card for each device.** The menu now shows every device on its own card, with its new apps on it.
- **Gear menu.** Settings, Check for Updates and Quit are now under the gear.

### Fixed

- **Steadier Wi-Fi connection.** An iPhone on Wi-Fi no longer drops out every few seconds, which could leave its wallpaper, icons and app list unread.
- **Clear locked message.** A locked iPhone or iPad now says it's locked, instead of asking for the cable or Wi-Fi it's already on.
- **No repeated retries.** A device that couldn't be read is no longer tried again every time another device connects or disconnects.
- **Correct iPad label.** An iPad that hasn't been read yet is no longer shown as an iPhone.
- **Sidebar messages fit.** Long messages in the sidebar no longer run into the snapshot below.

## [0.1.0] - 2026-12-27

### Added

- **Edit your Home Screen on your Mac.** Drag apps, folders, widgets and pages on iPhone or iPad layouts, place apps from the App Library using their menu, and resize widgets. On iPhone only, you can also leave gaps.
- **Apply your new layout.** See the list of changes before they go to your device. Sator saves your current layout first and reads the new one back.
- **Connect your iPhone or iPad.** Read its Home Screen over USB, through Finder's Wi-Fi sync, or over Wi-Fi after pairing once with a cable.
- **See your pages.** View iPhone and iPad Home Screens page by page, with changes marked on them.
- **Arrange with Apple Intelligence.** Describe what you want, such as "most used apps on the first 2 pages and the rest in folders". It runs on your Mac and makes a draft for you to review.
- **Sort your apps.** Sort by name, color, category or most used.
- **Make folders automatically.** Group apps into folders by App Store category or with Apple Intelligence.
- **Delete apps from your device.** Sator asks before deleting. A request like "Delete my 20 least used apps" puts them in To Delete, and nothing is deleted until you apply and confirm.
- **Undo the last Apply.** Put your previous layout back without a license.
- **Layout history.** Every changed layout is saved and shows what changed. You can restore, export or import layouts.
- **License for Apply.** In the released app, Apply needs a license, bought once for 3 Macs. Everything else and undoing the last Apply are free, and if you build the app from its source code you need no license.
- **Background checks.** Sator can check your devices in the background.
- **Keep track of new apps.** See a list of new apps and set rules for where to file them.
- **Nightly layout export.** Export each device's layout every night.
- **Use your own AI client.** Let AI clients read your layouts and edit a draft, which only you can apply. This is off by default.
- **Paired device check.** Over Wi-Fi and Wi-Fi sync, Sator checks that the device answering is the one you paired.
