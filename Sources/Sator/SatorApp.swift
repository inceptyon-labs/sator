import OSLog
import SwiftUI

private let log = Logger(subsystem: "com.inceptyon.sator", category: "window")

extension Notification.Name {
    /// Opening Sator again (Finder, Spotlight, `open`) shows the window.
    static let showMainWindow = Notification.Name("com.inceptyon.sator.showMainWindow")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set at launch, when the menu bar icon shows: a draft kept from the last quit can open
    /// before the window does.
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // macOS adds "Send Sator Feedback to Apple" to the Help menu, but feedback about Sator doesn't go to Apple.
        NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard let help = NSApp.mainMenu?.items.last?.submenu else { return }
                for item in help.items where item.title.contains("Feedback to Apple") {
                    help.removeItem(item)
                }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model?.shouldQuit() == false ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.willTerminate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        NotificationCenter.default.post(name: .showMainWindow, object: nil)
        return false
    }
}

@main
struct SatorApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()
    private let updater = Updater()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model, updater: updater)
        } label: {
            MenuBarIcon(model: model, updater: updater) { delegate.model = model }
        }
        .menuBarExtraStyle(.window)
        Window("Sator", id: "main") {
            MainWindow(model: model)
                // Room for the shelves beside the App Library.
                .frame(minWidth: 900, minHeight: 560)
                .onAppear {
                    log.notice("window shown")
                    delegate.model = model
                    // A regular app while the window is open: menu bar, Dock icon and ⌘-Tab.
                    NSApplication.shared.setActivationPolicy(.regular)
                }
                .onDisappear { NSApplication.shared.setActivationPolicy(.accessory) }
        }
        .defaultSize(width: 1280, height: 820)
        .defaultLaunchBehavior(.suppressed)
        .commands { SatorCommands(model: model, updater: updater) }
        Settings {
            SettingsView(model: model, updater: updater)
        }
    }
}

/// The menu bar icon. It's always on screen, so it opens the window when asked.
private struct MenuBarIcon: View {
    let model: AppModel
    let updater: Updater
    let onAppear: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Something changed on a device, or an update came out, since the menu was last opened.
        let hasNews = model.background.hasUnseenNotes || updater.hasUnseenVersion
        Image(systemName: hasNews ? "square.grid.3x3.topright.filled" : "square.grid.3x3.fill")
            .accessibilityLabel(news)
            .onAppear(perform: onAppear)
            .onChange(of: model.opensWindow, initial: true) { _, opens in
                guard opens else { return }
                model.opensWindow = false
                openWindow(id: "main")
                NSApplication.shared.activate()
            }
            .onReceive(NotificationCenter.default.publisher(for: .showMainWindow)) { _ in
                log.notice("opening window")
                openWindow(id: "main")
                NSApplication.shared.activate()
            }
    }

    private var news: String {
        (["Sator"] + (model.background.hasUnseenNotes ? ["new changes"] : [])
            + (updater.hasUnseenVersion ? ["update available"] : [])).joined(separator: ", ")
    }
}
