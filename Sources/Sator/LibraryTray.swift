import LayoutEngine
import SwiftUI

/// Installed apps that aren't on the Home Screen: drag one onto a page or place it from its menu,
/// or drop items here to move them to the App Library.
struct LibraryTray: View {
    let model: AppModel
    let draft: Draft
    @State private var targeted = false

    var body: some View {
        LibraryApps(model: model, draft: draft)
            .padding(12)
            .background(Color.accentColor.opacity(targeted ? 0.15 : 0))
            .dropDestination(for: String.self) { strings, _ in
                model.dropOnLibrary(strings, draft: draft)
            } isTargeted: { targeted = $0 }
    }
}

/// Finds and sorts the apps, apart from the drop target and the search field, so that neither a
/// drag over the tray nor a typed letter does it again.
private struct LibraryApps: View {
    let model: AppModel
    let draft: Draft

    var body: some View {
        LibraryList(apps: model.libraryApps(draft), model: model, draft: draft)
    }
}

private struct LibraryList: View {
    /// Nil until the device's apps have been read.
    let apps: [InstalledApp]?
    let model: AppModel
    let draft: Draft
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("App Library").font(.headline)
            TextField("Search", text: $search).textFieldStyle(.roundedBorder).focusedValue(\.isTyping, true)
            if let apps {
                let shown = search.isEmpty ? apps : apps.filter {
                    ($0.name ?? $0.bundleID).localizedCaseInsensitiveContains(search)
                }
                List(shown, id: \.bundleID) { app in
                    HStack(spacing: 8) {
                        IconView(id: app.bundleID, modified: nil, title: app.name ?? app.bundleID, size: 26,
                                 source: IconSource(assets: model.assets, udid: draft.udid,
                                                    fetches: model.isConnected(draft.udid),
                                                    epoch: model.assets.epochs[draft.udid] ?? 0))
                        Text(app.name ?? app.bundleID).lineLimit(1)
                        if app.isOffloaded {
                            Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
                        }
                    }
                    .draggable(draft.dragPayload(library: [app.bundleID]))
                    .contextMenu {
                        AddFromLibraryMenu(bundleID: app.bundleID, model: model, draft: draft)
                        if AppModel.deletionRefusal(app) == nil {
                            Divider()
                            Button("Delete App", role: .destructive) { model.deleteLibraryApps([app.bundleID], draft: draft) }
                        }
                    }
                }
                .listStyle(.plain)
                Text("\(apps.count) apps not on the Home Screen").font(.caption).foregroundStyle(.secondary)
            } else if let error = model.installedErrors[draft.udid] {
                Text(error).font(.caption).foregroundStyle(.red)
                Button("Try Again") { model.loadInstalled(draft.udid) }
                    .controlSize(.small)
                Spacer()
            } else if model.isConnected(draft.udid) {
                ProgressView(model.installedRetrying.contains(draft.udid)
                             ? "The \(model.noun(draft.udid)) didn't answer. Asking it again…" : "Reading the \(model.noun(draft.udid))'s apps…")
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                Text("Connect the \(model.noun(draft.udid)) to see its App Library.").foregroundStyle(.secondary)
                Spacer()
            }
        }
    }
}
