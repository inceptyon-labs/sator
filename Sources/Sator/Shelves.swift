import LayoutEngine
import SwiftUI

/// A shelf's name, and what happens to what's on it.
private struct ShelfTitle: View {
    let title: String
    let symbol: String
    let color: Color
    let words: String

    var body: some View {
        HStack(spacing: 10) {
            SymbolTile(symbol: symbol, color: color, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(words).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(words)
            }
        }
    }
}

/// The card a shelf is on. It lights up under a drag.
private struct ShelfCard: ViewModifier {
    let color: Color
    let targeted: Bool
    /// An empty shelf is a single line, in the middle.
    let centered: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: centered ? .leading : .topLeading)
            .background(color.opacity(targeted ? 0.18 : 0), in: shape)
            .background(.regularMaterial, in: shape)
            .overlay { shape.strokeBorder(targeted ? color : Color.primary.opacity(0.08), lineWidth: targeted ? 2 : 1) }
            .contentShape(shape)
    }
}

/// Items taken off the Home Screen to place later.
struct ParkingShelf: View {
    /// Widgets are drawn smaller than the icons beside them.
    static let widgetScale = 0.6

    /// A widget's size in icons. An iPad's covers half the cells an iPhone's does, at about the same size.
    static func cells(_ entry: EditableLayout.Entry, _ metrics: HomeScreenMetrics) -> CGSize {
        let span = entry.item.span(on: metrics)
        return CGSize(width: Double(span.columns), height: Double(span.rows)) * (metrics.isPad ? 2 : 1)
    }

    let model: AppModel
    let draft: Draft
    let context: RenderContext
    @State private var targeted = false

    var body: some View {
        let isEmpty = draft.layout.parked.isEmpty
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                // What applying does to Parking, once something is in it.
                ShelfTitle(title: "Parking", symbol: "parkingsign", color: isEmpty ? .gray : .accentColor,
                           words: isEmpty ? "Drop apps here to place them later."
                               : "When you apply, apps left here go to the App Library, folders are taken apart, and widgets and web clips are removed.")
                Spacer()
                if isEmpty {
                    // Only where there's room. A shelf that can't get narrower keeps the sidebar from
                    // closing, and the window's layout then never settles.
                    ViewThatFits(in: .horizontal) {
                        EmptySlots()
                        EmptySlots(count: 3)
                        Color.clear.frame(width: 0, height: 0)
                    }
                } else {
                    Menu("Sort") {
                        SortButtons(model: model, draft: draft, containers: [.parked])
                    }
                    .fixedSize()
                    .disabled(draft.busy != nil)
                }
            }
            if !isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(draft.layout.parked) { entry in
                            let side = context.geometry.icon * context.scale
                            let size = entry.isWidget
                                ? Self.cells(entry, context.geometry.metrics) * (side * Self.widgetScale)
                                : CGSize(width: side, height: side)
                            EditorItem(entry: entry, size: size, model: model, draft: draft, context: context,
                                       showsTitle: true)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .modifier(ShelfCard(color: .accentColor, targeted: targeted, centered: isEmpty))
        .dropDestination(for: String.self) { strings, _ in
            model.drop(strings, on: draft, at: .end(.parked))
        } isTargeted: { targeted = $0 }
    }
}

/// Apps to delete from the phone, with their data, at Apply.
struct DeleteShelf: View {
    let model: AppModel
    let draft: Draft
    let context: RenderContext
    @State private var targeted = false

    var body: some View {
        let isEmpty = draft.layout.toDelete.isEmpty
        VStack(alignment: .leading, spacing: 8) {
            ShelfTitle(title: "To Delete", symbol: "trash.fill", color: isEmpty ? .gray : .red,
                       words: isEmpty ? "Drop apps here to delete them from the \(model.noun(draft.udid))."
                           : "When you apply, these are deleted from the \(model.noun(draft.udid)) with their data, after you confirm.")
            if !isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(draft.layout.toDelete) { entry in
                            let side = context.geometry.icon * context.scale
                            // A drop on one goes to the shelf, which checks the apps can be deleted.
                            EditorItem(entry: entry, size: CGSize(width: side, height: side), model: model, draft: draft,
                                       context: context, showsTitle: true, note: entry.appID.flatMap { draft.useNotes[$0] },
                                       takesDrops: false)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .modifier(ShelfCard(color: .red, targeted: targeted, centered: isEmpty))
        .dropDestination(for: String.self) { strings, _ in
            model.dropOnDelete(strings, draft: draft)
        } isTargeted: { targeted = $0 }
    }
}
