import LayoutEngine
import SwiftUI

/// The open folder over the pages, as on the phone: its name at the top, typed straight into
/// the layout, and its pages below. Click outside it, press Esc, or drag something out of it
/// to close it.
struct FolderOverlay: View {
    let folderID: Int
    let model: AppModel
    let draft: Draft
    let context: RenderContext
    /// The name it opened with, kept while the field is empty.
    @State private var original: String
    @State private var name: String
    @FocusState private var naming: Bool

    init(folderID: Int, model: AppModel, draft: Draft, context: RenderContext) {
        self.folderID = folderID
        self.model = model
        self.draft = draft
        self.context = context
        let name = draft.layout.entry(folderID)?.item.displayName ?? ""
        _original = State(initialValue: name)
        _name = State(initialValue: name)
    }

    var body: some View {
        let folder = draft.layout.entry(folderID)
        let pages = folder?.folderPages ?? []
        ZStack {
            Color.black.opacity(0.4)
                // It fades out toward the hint and the shelves, which stay in use.
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                             .init(color: .black, location: 0.95), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
                .dropDestination(for: String.self) { _, _ in }
                .onDropSessionUpdated { session in
                    // Only a drag out of the folder closes it, so apps from Parking can come in.
                    if session.phase == .entering, let start = draft.dragStart,
                       draft.layout.entry(folderID)?.contents.contains(where: { $0.id == start }) == true {
                        close()
                    }
                }
            VStack(spacing: 16) {
                TextField("Folder name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .focused($naming)
                    .focusedValue(\.isTyping, true)
                    .onSubmit { naming = false }
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(naming ? 0.1 : 0.05)))
                    .frame(width: 320)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(pages.indices, id: \.self) { page in
                            FolderPage(folderID: folderID, page: page, entries: pages[page], model: model, draft: draft,
                                       context: context)
                        }
                        FolderPage(folderID: folderID, page: pages.count, entries: [], model: model, draft: draft,
                                   context: context)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                // Whole pages, up to three, so none shows cut in half; more scroll.
                .frame(width: Double(min(pages.count + 1, 3)) * (FolderPage.width(context) + 16) - 16)
                HStack {
                    Menu("Sort") {
                        SortButtons(model: model, draft: draft, containers: [.folder(folderID, page: nil)])
                    }
                    .fixedSize()
                    .disabled(draft.busy != nil)
                    Text("Drag an app out to take it out of the folder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Done", action: close)
                }
            }
            .padding(22)
            .fixedSize(horizontal: true, vertical: false)
            .background {
                // Takes drops that miss the folder's pages, so they don't reach the backdrop.
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.thickMaterial)
                    .dropDestination(for: String.self) { _, _ in }
            }
            .shadow(color: .black.opacity(0.3), radius: 24)
            .padding(40)
        }
        .onExitCommand(perform: close)
        .onAppear {
            // A folder just made is named "Folder": start with its name ready to type over.
            naming = original == "Folder"
        }
        .onChange(of: folder?.item.displayName) { _, new in
            // An undo changed it.
            if let new, trimmed(new) != trimmed(typed(name)) { name = new }
        }
        .onChange(of: name) { _, new in draft.rename(folder: folderID, to: typed(new)) }
    }

    /// The name the field gives the folder: what's typed, or the name it had while it's empty.
    private func typed(_ text: String) -> String {
        trimmed(text).isEmpty ? original : text
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func close() {
        draft.open(folder: nil)
    }
}

private struct FolderPage: View {
    let folderID: Int
    let page: Int
    let entries: [EditableLayout.Entry]
    let model: AppModel
    let draft: Draft
    let context: RenderContext
    @State private var targeted = false

    static func side(_ context: RenderContext) -> Double {
        context.geometry.icon * context.scale * 0.8
    }

    static func width(_ context: RenderContext) -> Double {
        (side(context) + 26) * Double(context.geometry.metrics.folderColumns) + 10
    }

    var body: some View {
        let side = Self.side(context)
        let columns = context.geometry.metrics.folderColumns
        let rows = context.geometry.metrics.folderRows
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(side + 16), spacing: 10), count: columns), spacing: 10) {
            ForEach(entries) { entry in
                EditorItem(entry: entry, size: CGSize(width: side, height: side), model: model, draft: draft,
                           context: context, showsTitle: true)
            }
        }
        .padding(10)
        .frame(width: Self.width(context), height: (side + 30) * Double(rows) + 20, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(targeted ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.06)))
        .overlay {
            if entries.isEmpty {
                Text("New page").font(.caption).foregroundStyle(.secondary)
            }
        }
        .dropDestination(for: String.self) { strings, _ in
            model.drop(strings, on: draft, at: .end(.folder(folderID, page: page)))
        } isTargeted: { targeted = $0 }
    }
}
