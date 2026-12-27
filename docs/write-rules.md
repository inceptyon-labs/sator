# Rules every write follows

A wrong write can rearrange someone's whole Home Screen, so everything that writes a layout to a device follows these.

1. **Back up first, read back after.**
   1. Save the current layout.
   2. Write the new one.
   3. Read it on a new connection, because SpringBoard closes the connection after a write.
   4. Compare. If the readback differs, write the backup back and report.
2. **Send `{buttonBar, iconLists, ignored}`.** `ignored` lists every installed User and System app that isn't on a page, including placeholders (`ShowPlaceholders: true`). Without it, iOS moves App Library apps onto pages.
3. **Keep SpringBoard's item dictionaries as read.** Move the dictionaries SpringBoard sent, and never rebuild an item from parsed fields. Writing an unchanged layout must read back identical. The one field an edit changes is a widget's `gridSize`, when it's resized.
4. **Configured widgets keep their id.** Write the widget with `uniqueIdentifier` set to its `userSelectedElementIdentifier`. Otherwise iOS gives it a new id and its settings are lost.
5. **Offloaded apps are written in SpringBoard's own form,** without `bundleIdentifier`.
6. **A layout is tied to the UDID it was read from.** Writing it to another device is refused.
7. **Gaps need pins.** A read has no cell positions, so empty cells close on write. To keep gaps:
   - Send pins as `listUniqueIdentifiers` plus `listMetadata.fixedLocations`.
   - Remember the pins with each snapshot, because a readback can't show them.
8. **An iPad gets no pins.** How it takes them isn't known, so its gaps close on write and the editor refuses new ones. It also lists second copies of an app, as `iconType: app` with an id of their own; like widget stacks, they're written as read.
9. **AI clients never write.** They can edit a draft and open its list of changes in Sator. Only the user can apply it, in Sator's window.

Rules 4, 5 and 7 come from the engine patches in [Rejig](https://github.com/rejig-app/rejig).
