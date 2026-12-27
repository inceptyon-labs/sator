import FoundationModels
import LayoutEngine
import Observation
import os
import SwiftUI

private let log = Logger(subsystem: "com.inceptyon.sator", category: "smart-folders")

/// Puts apps into folders by what they're for, with Apple's on-device model. Only the App
/// Store category lookup goes online, as for Sort by Category. The model's context is short,
/// so it goes in two steps: it names the folders from every app's name and App Store category,
/// then puts the apps in them a batch at a time, choosing only among those names. Apps it
/// can't place stay where they are.
@MainActor
@Observable
final class SmartFolders {
    /// The pages whose apps it sorts.
    let pages: [Int]
    /// What the person wants kept in mind, such as "golf apps together".
    var note = ""
    private(set) var progress: String?
    private(set) var problem: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(pages: [Int]) {
        self.pages = pages
    }

    var isRunning: Bool { progress != nil }

    /// Why the model can't run on this Mac now, or nil when it can.
    static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): "This Mac can't run Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): "Turn on Apple Intelligence in System Settings to use this."
        case .unavailable(.modelNotReady): "Apple Intelligence is still getting its model ready. Try again in a few minutes."
        case .unavailable: "Apple Intelligence isn't available right now."
        }
    }

    func start(model: AppModel, draft: Draft) {
        // Set before the task starts, so a second click finds it running.
        guard !isRunning else { return }
        problem = nil
        progress = "Looking up App Store categories…"
        task = Task { await run(model: model, draft: draft) }
    }

    func cancel() {
        task?.cancel()
    }

    private static let batchSize = 40
    private static let none = "None"

    private func run(model: AppModel, draft: Draft) async {
        defer { progress = nil }
        let layout = draft.layout
        let entries = pages.flatMap { layout.pages.indices.contains($0) ? layout.pages[$0].entries : [] }
        let pinned = Set(pages.flatMap { layout.pages.indices.contains($0) ? Array(layout.pages[$0].pins.keys) : [] })
        let loose = entries.filter { $0.appID != nil && !pinned.contains($0.id) }
        let folders = entries.filter(\.isFolder)
        guard loose.count >= 2 else {
            problem = "There aren't apps outside folders here to sort."
            return
        }
        let revision = draft.revision
        let found = await model.categories.categories(for: loose.compactMap(\.appID))
        let apps = loose.map { entry in
            App(id: entry.id, name: model.title(entry, in: draft), category: entry.appID.flatMap { found[$0] })
        }
        let existing = folders.compactMap(\.item.displayName)
        do {
            guard let (names, choices) = try await choose(for: apps, existing: existing) else {
                problem = "Apple Intelligence didn't suggest any folders. Try again, or add a note."
                return
            }
            log.notice("folders for \(apps.count) apps: \(names.count) names, \(choices.count) apps placed; none: \(apps.count - choices.count)")
            try Task.checkCancellation()
            guard model.stillCurrent(draft, revision) else {
                problem = "The layout changed while this was working. Try it again."
                return
            }
            guard apply(choices, names: names, folders: folders, draft: draft) else { return }
            if model.smartFolders === self { model.smartFolders = nil }
        } catch is CancellationError {
            return
        } catch {
            log.error("smart folders failed: \(String(describing: error), privacy: .public)")
            problem = Self.message(for: error)
        }
    }

    /// Names the folders for these apps and picks one for each app, by entry id. An app no
    /// folder fits is missing. Nil when the model suggests no folders.
    func choose(for apps: [App], existing: [String]) async throws -> (names: [String], choices: [Int: String])? {
        progress = "Choosing folders…"
        // The folders already here are choices too, so apps join them rather than a
        // new folder with a similar name.
        let suggested = try await folderNames(for: apps, existing: existing)
        let names = Self.unique(existing + suggested)
        guard !names.isEmpty else { return nil }
        var choices: [Int: String] = [:]
        for start in stride(from: 0, to: apps.count, by: Self.batchSize) {
            try Task.checkCancellation()
            let batch = Array(apps[start..<min(start + Self.batchSize, apps.count)])
            progress = "Putting apps in folders (\(start + batch.count) of \(apps.count))…"
            choices.merge(try await assign(batch, to: names)) { $1 }
        }
        return (names, choices)
    }

    struct App {
        let id: Int
        let name: String
        let category: String?

        var line: String { category.map { "\(name) (\($0))" } ?? name }
    }

    @Generable
    struct FolderNames {
        @Guide(description: "Folder names, one or two words each, in Title Case, without emoji", .count(2...12))
        var names: [String]
    }

    private var noteLine: String {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return note.isEmpty ? "" : "\nWhat the person wants: \(note)\n"
    }

    private func session() -> LanguageModelSession {
        LanguageModelSession(instructions: """
            You organize the apps on an iPhone Home Screen into folders by what each app is for. \
            Folder names are short, like the ones iOS suggests: one or two words. \
            Never use a vague name such as Apps, Other, Misc or General.
            """)
    }

    /// Names for new folders, for what the folders already here don't cover.
    private func folderNames(for apps: [App], existing: [String]) async throws -> [String] {
        let about = max(3, min(8, apps.count / 12))
        let already = existing.isEmpty ? "" : """

            Folders already here: \(existing.joined(separator: ", ")). \
            Don't repeat these or suggest names that mean the same.

            """
        let prompt = """
            Apps, with their App Store category:
            \(apps.map { "- \($0.line)" }.joined(separator: "\n"))
            \(already)\(noteLine)
            Suggest about \(about) new folders that group these apps by what they're for.
            """
        let response = try await session().respond(to: prompt, generating: FolderNames.self,
                                                   options: GenerationOptions(temperature: 0.3))
        // "Food" would repeat a folder named "Food & Drink".
        let taken = existing.map { Set($0.lowercased().split(separator: " ")) }
        return Self.unique(response.content.names).filter { name in
            let words = Set(name.lowercased().split(separator: " "))
            return !taken.contains { $0.isSuperset(of: words) }
        }
    }

    /// Names that say nothing about what's in the folder.
    private static let vague: Set<String> = ["apps", "app", "other", "others", "misc", "miscellaneous", "general",
                                             "more", "extras", "stuff", "everything", "none"]

    /// Trimmed, without vague or repeated names, in order.
    private static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= 30 && !vague.contains($0.lowercased()) }
            .filter { seen.insert($0.lowercased()).inserted }
    }

    /// The folder each app goes in, by entry id. The model picks from `names` or None.
    private func assign(_ batch: [App], to names: [String]) async throws -> [Int: String] {
        let folder = DynamicGenerationSchema(name: "Folder", anyOf: names + [Self.none])
        let properties = batch.indices.map { DynamicGenerationSchema.Property(name: "app\($0)", schema: folder) }
        let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Folders", properties: properties),
                                          dependencies: [])
        let prompt = """
            Folders: \(names.joined(separator: ", ")).
            \(noteLine)
            Put each app in the folder it fits best, or \(Self.none) if no folder fits.
            \(batch.indices.map { "app\($0): \(batch[$0].line)" }.joined(separator: "\n"))
            """
        // The prompt lists the folders already, so the schema stays out of it to save room.
        let response = try await session().respond(to: prompt, schema: schema, includeSchemaInPrompt: false,
                                                   options: GenerationOptions(temperature: 0.3))
        var out: [Int: String] = [:]
        for (index, app) in batch.enumerated() {
            if let name = try? response.content.value(String.self, forProperty: "app\(index)"), name != Self.none {
                out[app.id] = name
            }
        }
        return out
    }

    /// Makes the folders as one edit. Apps join an existing folder of the same name; a new
    /// folder needs two apps and goes where its first app was. With more than one page, the
    /// pages then fill in from the start to close the gaps the apps left. Returns whether it
    /// made them; when not, `problem` says why.
    private func apply(_ choices: [Int: String], names: [String], folders: [EditableLayout.Entry], draft: Draft) -> Bool {
        let order = pages.flatMap { draft.layout.pages.indices.contains($0) ? draft.layout.pages[$0].entries : [] }.map(\.id)
        let groups = names.compactMap { name -> (ids: [Int], folder: Int?, name: String)? in
            let ids = order.filter { choices[$0] == name }
            let folder = folders.first { $0.item.displayName?.caseInsensitiveCompare(name) == .orderedSame }?.id
            return !ids.isEmpty && (folder != nil || ids.count >= 2) ? (ids, folder, name) : nil
        }
        guard !groups.isEmpty else {
            problem = "Apple Intelligence didn't find apps that go together here. Try again, or add a note."
            return false
        }
        var parked = 0
        let made = draft.edit { layout in
            for group in groups {
                if let folder = group.folder {
                    try layout.move(group.ids, to: .end(.folder(folder, page: nil)))
                } else {
                    try layout.makeFolder(named: group.name, from: group.ids)
                }
            }
            if pages.count > 1 { parked = layout.fillFromStart() }
        }
        guard made else {
            problem = draft.message
            draft.message = nil
            return false
        }
        if parked > 0 { draft.message = "\(parked) didn't fit and went to Parking." }
        return true
    }

    static func message(for error: any Error) -> String {
        let declined = "Apple Intelligence declined this. Try other words, or one page at a time."
        let tooMuch = "That's more than Apple Intelligence can take at once. Try fewer apps at a time."
        let language = "Apple Intelligence doesn't support this Mac's language yet."
        let notReady = "Apple Intelligence isn't ready. Try again in a few minutes."
        // macOS 27 throws these in place of GenerationError.
        if #available(macOS 27.0, *) {
            switch error {
            case LanguageModelError.guardrailViolation, LanguageModelError.refusal: return declined
            case LanguageModelError.contextSizeExceeded: return tooMuch
            case LanguageModelError.unsupportedLanguageOrLocale: return language
            case SystemLanguageModel.Error.assetsUnavailable: return notReady
            default: break
            }
        }
        switch error as? LanguageModelSession.GenerationError {
        case .guardrailViolation, .refusal: return declined
        case .exceededContextWindowSize: return tooMuch
        case .unsupportedLanguageOrLocale: return language
        case .assetsUnavailable: return notReady
        default: return "Apple Intelligence couldn't sort the apps: \(error.localizedDescription)"
        }
    }
}

/// Asks what to keep in mind, then makes the folders, showing where it's got to.
struct SmartFoldersSheet: View {
    let model: AppModel
    let draft: Draft
    @Bindable var run: SmartFolders

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetTitle(title: "Make Folders with Apple Intelligence", symbol: "folder.fill", color: .indigo)
            Text(description)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Anything to keep in mind? For example: golf apps together, or fewer, bigger folders",
                      text: $run.note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.title3)
                .lineLimit(2...4)
                .padding(12)
                .background(.quinary, in: .rect(cornerRadius: 12, style: .continuous))
                .disabled(run.isRunning)
            if let reason = SmartFolders.unavailableReason ?? run.problem {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let progress = run.progress {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progress).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    run.cancel()
                    model.smartFolders = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("Make Folders") { run.start(model: model, draft: draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(run.isRunning || SmartFolders.unavailableReason != nil)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var description: String {
        let scope = run.pages.count == 1 ? "on page \(run.pages[0] + 1)" : "on every page"
        let after = run.pages.count == 1 ? "" : " Then the pages fill in from the start."
        return "Groups the apps \(scope) that aren't in folders by what they're for, and names the folders.\(after) Apple Intelligence runs on this Mac, and Undo takes it back."
    }
}
