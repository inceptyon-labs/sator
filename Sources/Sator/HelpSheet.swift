import SwiftUI

/// Help ▸ Sator Help: how the editor works, and the shortcuts.
struct HelpSheet: View {
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 12) {
                        Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 52, height: 52)
                            .accessibilityHidden(true)
                        Text("Sator Help").font(.title.bold())
                    }
                    section("Reading") {
                        Text("Sator reads a phone's Home Screen when it connects, by cable or over Wi-Fi once it's paired. Read Now reads it again. Every read is kept in the history, with what changed since the one before.")
                    }
                    section("Editing") {
                        Text("Edit Layout opens the Home Screen as a draft. Nothing reaches the phone until you apply it.")
                        Text("Drop an app on the middle of another app to make a folder, or on a folder to put it in.")
                        Text("Drop it on the left or right side of an item to put it there.")
                        Text("On an iPhone, drop it on an empty spot to leave a gap: the app stays at that spot.")
                        Text("Click an item to select it, ⌘-click to select more, or use the arrow keys. Shift-arrows add to the selection, Space adds or removes the item, and ⌘A selects the page.")
                        Text("Option-arrows move the selection one spot, onto the next page at either end. Layout ▸ Move into Folder puts it in a folder.")
                        Text("Double-click a folder, or select it and press Return, to open it. Esc or Done closes it.")
                        Text("Drag a page by \(Image(systemName: "line.3.horizontal")) onto another page's title to move it.")
                        Text("In Parking or a folder, hold Option as you drop on a folder to put the items in front of it instead of in it.")
                    }
                    section("Widgets") {
                        Text("Drag a widget to move it. Widget Size, in its menu, makes it small, medium or large, if the widget comes in that size. To change what it shows, touch and hold it on the phone and choose Edit Widget.")
                    }
                    section("Arranging") {
                        Text("Arrange with Apple Intelligence takes a request in your own words, such as “most used apps on the first 2 pages and the rest in folders”. Name apps, a kind of app, the most or least used, the ones you never use, or everything else, and say where they go: pages, folders, the dock or the App Library.")
                        Text("“Delete my 20 least used apps”, or “delete the apps I never use except Delta”, as the whole request, puts them in To Delete with how much you opened them; drag out any you want to keep. Apple’s apps, the dock’s and ones Sator saw arrive in the last four weeks are left alone. The iPhone has to be connected. An app you rarely open, such as an airline’s or an authenticator, looks unused too, so check the list.")
                        Text("Arrange sorts each page, or every page as one run, by name, color, App Store category or most used. Fill Pages from the Start closes the gaps and empty pages.")
                        Text("By Most Used puts the apps you opened most in the last four weeks first; a folder counts all its apps. It reads the history iCloud syncs to this Mac when Siri is on in iCloud settings on both, and needs Full Disk Access. Requests about the apps you use read it too.")
                        Text("Make Folders by Category groups apps by their App Store category. Make Folders with Apple Intelligence groups them by what they're for and names the folders, on this Mac; a note steers it.")
                        Text("Take Apps Out of Every Folder puts each folder's apps where it was. What no longer fits goes onto a new page after it.")
                        Text("Move Offloaded Apps to App Library and Keep Only Page 1 clear out the pages. Undo takes back any of these.")
                    }
                    section("Parking") {
                        Text("Parking holds what you take off the pages. When you apply, apps left there go to the App Library, folders are taken apart, and widgets and web clips are removed.")
                    }
                    section("To Delete") {
                        Text("Delete App, in an app's menu or the App Library's, puts it in To Delete. Apply asks once more, writes the layout, and then deletes the apps from the phone with their data. Apps that come with iOS are deleted on the phone.")
                    }
                    section("In the background") {
                        Text("Sator reads each connected device every 30 minutes, or as often as Settings ▸ General says, and keeps a snapshot when the layout changed. The menu bar icon shows a mark when apps were added or deleted or pages changed.")
                        Text("New apps wait in the menu. File New Apps opens a draft with them where Settings ▸ New Apps sends them, for you to review and apply.")
                    }
                    section("Applying") {
                        Text("Review Changes lists every change. Apply saves the phone's current layout first, writes the new one, and reads it back. If the phone doesn't read back as sent, the layout from before is written back.")
                        Text("Restore puts an older snapshot back on the phone the same way.")
                        if License.isRequiredByBuild {
                            Text("Applying and restoring need a license, which Settings ▸ License takes. Restoring the layout from before Sator's last write doesn't.")
                        }
                        Text("Quitting with changes not yet applied offers to keep them: they open again the next time Sator starts.")
                    }
                    section("Shortcuts") {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                            ForEach(Self.shortcuts, id: \.0) { action, keys in
                                GridRow {
                                    Text(action)
                                    Text(keys).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 540, height: 600)
    }

    private static let shortcuts: [(String, String)] = [
        ("Read Now", "⌘R"),
        ("Edit Layout", "⌘E"),
        ("Review Changes", "⌘↩"),
        ("Move to Parking", "⌫ or ⌘⌫"),
        ("New Folder", "⇧⌘N"),
        ("Undo, Redo", "⌘Z, ⇧⌘Z"),
        ("Select the page", "⌘A"),
        ("Move the selection", "⌥ arrow keys"),
        ("Import, Export", "⌘O, ⇧⌘E"),
        ("Show App Names", "⌥⌘N"),
        ("Show or hide the sidebar", "⌃⌘S"),
        ("Show or hide the right panel", "⌃⌘I"),
    ]

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
