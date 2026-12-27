import FoundationModels
import LayoutEngine
import Observation
import os
import SwiftUI

private let log = Logger(subsystem: "com.inceptyon.sator", category: "smart-arrange")

/// Arranges the whole Home Screen from a request typed in words, such as "most used apps on the
/// first 2 pages and the rest in folders". Apple's on-device model splits the request into
/// parts, picks the apps a part names by kind, and makes the folders. `RequestPart` reads the
/// rest from the words. The result is one edit of the draft.
///
/// The model has no part in deleting. A request that mentions it has to be a `DeletionRequest`
/// as a whole, and only puts apps in To Delete.
@MainActor
@Observable
final class SmartArrange {
    var request = ""
    /// What it understood, a line for each part of the request.
    private(set) var plan: [String] = []
    private(set) var problem: String?
    private(set) var needsFullDiskAccess = false
    private var step: String?
    private var folders: SmartFolders?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isRunning: Bool { step != nil }
    /// Making folders says how far it's got itself.
    var progress: String? { folders?.progress ?? step }

    func start(model: AppModel, draft: Draft) {
        guard !isRunning, !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        problem = nil
        needsFullDiskAccess = false
        plan = []
        step = "Reading your request…"
        task = Task {
            defer {
                step = nil
                folders = nil
            }
            do {
                try await run(model: model, draft: draft)
            } catch is CancellationError {
                return
            } catch let error as Refusal {
                problem = error.message
            } catch let error as AppUsage.Failure {
                problem = error.message
                needsFullDiskAccess = error == .needsFullDiskAccess
            } catch let error as EditError {
                problem = error.description
            } catch {
                log.error("arranging failed: \(String(describing: error), privacy: .public)")
                problem = SmartFolders.message(for: error)
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Why a request can't be done, in words for the sheet.
    private struct Refusal: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private struct Step {
        var part: RequestPart
        /// The words that name the apps, such as "golf apps".
        var words: String
        var folderName: String
        var ids: [Int] = []
    }

    // MARK: - reading the request

    @Generable
    struct Parts {
        @Guide(description: "The parts of the request in order, in its own words", .count(1...8))
        var parts: [String]
    }

    @Generable
    struct Reading {
        @Generable enum Apps: String { case specific, mostUsed, notUsed, everythingElse }
        @Generable enum Place: String { case pages, laterPages, lastPage, dock, appLibrary }

        @Guide(description: "The words that name the apps, without where they go")
        var words: String
        var apps: Apps
        var place: Place
        @Guide(description: "The folder's name, one or two words, if it says a folder; otherwise empty")
        var folderName: String
    }

    /// The same request reads the same way each time.
    private static let greedy = GenerationOptions(temperature: 0)

    private func split(_ request: String) async throws -> [String] {
        if let parts = RequestPart.split(request) { return parts }
        let session = LanguageModelSession(instructions: """
            You split a request about arranging iPhone apps into parts, one for each group of apps it names. \
            Copy its words, and keep with each group where it goes and how. Never add a part the request doesn't have.

            "top apps on page 1, travel on page 3, the rest in folders after that"
            parts: "top apps on page 1", "travel on page 3", "the rest in folders after that"
            "news and photo apps in a folder on page 4"
            parts: "news and photo apps in a folder on page 4"
            "Maps, Notes and Books in the dock and hide everything else"
            parts: "Maps, Notes and Books in the dock", "hide everything else"
            "favorites and Clock on page 2"
            parts: "favorites on page 2", "Clock on page 2"
            """)
        let parts = try await session.respond(to: "\"\(request)\"", generating: Parts.self, options: Self.greedy).content.parts
        // It sometimes answers with one of the examples above, or drops a word.
        guard RequestPart.covers(request, parts) else {
            throw Refusal("Apple Intelligence didn't follow all of that. Nothing changed. Try other words, or fewer groups at a time.")
        }
        return parts
    }

    private func read(_ text: String) async throws -> Step {
        let settled = RequestPart(text)
        if settled.apps != .named, settled.place != .unstated, settled.grouping != .oneFolder {
            // The words said it all.
            return Step(part: settled, words: text, folderName: "")
        }
        let session = LanguageModelSession(instructions: """
            You read one instruction about where apps go on an iPhone Home Screen.

            apps:
            - specific: one kind of app, or apps by name, such as travel, or Maps and Notes
            - mostUsed: the apps used most, every day or favorites
            - notUsed: only if it says apps that aren't used
            - everythingElse: only if it says everything, the rest, or all apps
            place:
            - pages: page numbers it gives
            - laterPages: after other pages, or it doesn't say where
            - lastPage: the last page
            - dock
            - appLibrary: hidden or removed from the Home Screen

            "top apps on page 1": top apps, mostUsed, pages
            "travel on page 3": travel, specific, pages
            "news apps in a folder on page 4": news apps, specific, pages, "News"
            "the rest in folders after that": the rest, everythingElse, laterPages
            "Maps, Notes and Books in the dock": Maps, Notes and Books, specific, dock
            "hide what I don't use": what I don't use, notUsed, appLibrary
            "travel last": travel, specific, lastPage
            """)
        let reading = try await session.respond(to: "\"\(text)\"", generating: Reading.self, options: Self.greedy).content
        let part = Self.fill(settled, from: reading, text: text)
        // "Clean up my phone" says nothing this can do.
        if part.apps == .named, part.place == .unstated, part.grouping == .loose, part.order == .asIs,
           !text.contains(/\btogether\b/.ignoresCase()) {
            throw Refusal("“\(text)” doesn't say where apps should go, such as a page, the dock, folders or the App Library. Nothing changed.")
        }
        return Step(part: part, words: Self.appWords(reading, in: text),
                    folderName: reading.folderName.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Where the words settle it, they win; the model fills in what they leave open.
    private static func fill(_ settled: RequestPart, from reading: Reading, text: String) -> RequestPart {
        var part = settled
        if part.apps == .named, reading.apps == .mostUsed { part.apps = .mostUsed(nil) }
        if part.place == .unstated {
            switch reading.place {
            case .lastPage where part.apps != .everything && text.contains(/\b(?:last|end|back|final)\b/.ignoresCase()): part.place = .last
            case .dock: part.place = .dock
            case .appLibrary where part.grouping == .loose && part.order == .asIs: part.place = .library
            case .pages, .laterPages, .lastPage, .appLibrary: break
            }
        }
        return part
    }

    /// The words that name the apps, without what to do with them or where they go.
    private static func appWords(_ reading: Reading, in text: String) -> String {
        // Words the request doesn't have name nothing in it.
        let said = Set(words(text))
        return (words(reading.words).allSatisfy(said.contains) && !reading.words.isEmpty ? reading.words : text)
            .replacing(/^(?:please )?(?:keep|leave|put|move|place|have|get|add|bring|stick)\s/.ignoresCase(), with: "")
            .replacing(/\s(?:in|into) (?:a|an|one|my|the) (?:\w+ )?folder\b.*$/.ignoresCase(), with: "")
            .replacing(/\s(?:in|on|to|into|onto|at) (?:the |my )?(?:dock|app library|(?:first |last )?page\b.*)$/.ignoresCase(), with: "")
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: - arranging

    private func run(model: AppModel, draft: Draft) async throws {
        guard !DeletionRequest.isMentioned(in: request) else { return try await queueDeletions(model: model, draft: draft) }
        let revision = draft.revision
        let texts = try await split(request)
        try check(texts.map(RequestPart.init))
        var steps = try await readSteps(texts)
        plan = steps.map { Self.line($0, alone: steps.count == 1) }

        var layout = draft.layout
        let onHome = layout.appIDs
        // The apps in the App Library can be asked for by name or be among the most used. They
        // wait in Parking, and the ones no part takes go back.
        let library = (model.installed[draft.udid] ?? []).filter { $0.isShownInLibrary && !onHome.contains($0.bundleID) }
        let added = try layout.add(model.libraryItems(library.map(\.bundleID), draft: draft), to: .end(.parked))
        let arranger = Arranger(model: model, draft: draft, added: Set(added))

        try await lookUpCategories(for: steps, in: layout, model: model)
        try await pickApps(&steps, layout: layout, arranger: arranger)
        try Task.checkCancellation()
        let (parked, moved) = try await place(steps, in: &layout, arranger: arranger)
        layout.remove(layout.parked.map(\.id).filter(Set(added).contains))
        try Task.checkCancellation()
        guard model.stillCurrent(draft, revision) else {
            throw Refusal("The layout changed while this was working. Try it again.")
        }
        draft.edit { $0 = layout }
        let notes = Self.notes(on: steps, in: layout, parked: parked, moved: moved)
        if !notes.isEmpty { draft.message = notes.joined(separator: " ") }
        if model.smartArrange === self { model.smartArrange = nil }
    }

    private func readSteps(_ texts: [String]) async throws -> [Step] {
        var steps: [Step] = []
        for text in texts {
            try Task.checkCancellation()
            let step = try await read(text)
            for name in step.part.alsoNamed {
                var named = step
                named.part.apps = .named
                named.words = name
                steps.append(named)
            }
            steps.append(step)
        }
        // One part covers the rest of the apps; a second would have none left.
        let isRest = { (step: Step) in step.part.apps == .everything }
        return steps.enumerated().filter { i, step in !isRest(step) || i == steps.firstIndex(where: isRest) }.map(\.element)
    }

    /// Looked up here for every app, and only here, so the lookup doesn't show which ones are used most.
    private func lookUpCategories(for steps: [Step], in layout: EditableLayout, model: AppModel) async throws {
        guard steps.contains(where: { $0.part.grouping == .folders || $0.part.order == .category || $0.part.apps == .named }) else { return }
        step = "Looking up App Store categories…"
        _ = await model.categories.categories(for: Array(layout.appIDs))
        if steps.contains(where: { $0.part.order == .category }), !layout.appIDs.allSatisfy(model.categories.isKnown) {
            throw Self.noCategories
        }
    }

    /// What didn't go as asked, for the window.
    private static func notes(on steps: [Step], in layout: EditableLayout, parked: Int, moved: (asked: Int, got: Int)?) -> [String] {
        let hidden = steps.filter { $0.part.place == .library }
        let hidesRest = hidden.contains { $0.part.apps == .everything }
        let hiddenIDs = Set(hidden.flatMap(\.ids)), placedIDs = Set(steps.filter { $0.part.place != .library }.flatMap(\.ids))
        let clips = (layout.pages.flatMap(\.entries) + layout.dock).outOfFolders.count {
            $0.isIcon && $0.appID == nil && (hidesRest ? !placedIDs.contains($0.id) : hiddenIDs.contains($0.id))
        }
        return [
            parked > 0 ? "\(parked) didn't fit and went to Parking." : nil,
            clips > 0 ? "\(clips) web \(clips == 1 ? "clip" : "clips") can't go to the App Library, so \(clips == 1 ? "it" : "they") stayed." : nil,
            moved.map { "The Home Screen keeps no empty pages, so what goes on page \($0.asked + 1) is on page \($0.got + 1)." }
        ].compactMap { $0 }
    }

    private static var noCategories: Refusal {
        Refusal("\(CategoryStore.unreachable) Nothing changed.")
    }

    /// Stops at a part it can't do as asked, before anything changes.
    private func check(_ parts: [RequestPart]) throws {
        for part in parts {
            let why: String
            switch part.issue {
            case nil: continue
            case .notPlacing: why = "This arranges apps, so it can't do “\(part.text)”."
            case .negated: why = "This can't follow “\(part.text)”. Say where apps should go instead."
            case .otherTime: why = "Sator counts app use over the last four weeks only, so it can't tell for “\(part.text)”."
            case .exceptions: why = "This can leave apps out only when it picks them by use, so it can't do “\(part.text)”."
            case .narrowed(let word): why = "This doesn't know what to do with “\(word)” in “\(part.text)”. Pick apps by use, or by name or kind, but not both at once."
            case .place: why = "This can't do “\(part.text)”. Name the apps, and say where they should go."
            case .pagesApart: why = "This fills pages next to each other, such as pages 1 to 3, so it can't do “\(part.text)”. Ask for each page by itself."
            case .dockFolder: why = "This can't make a folder in the dock, so it can't do “\(part.text)”."
            }
            throw Refusal(why + " Nothing changed.")
        }
    }

    /// Puts the least used apps in To Delete, with how much they're used. The dock's apps stay,
    /// and so do Apple's and ones installed lately.
    private func queueDeletions(model: AppModel, draft: Draft) async throws {
        guard let asked = DeletionRequest(request) else {
            throw Refusal("To queue apps for deletion, ask for just that: “delete my 10 least used apps” or “delete the apps I never use except Delta”. It can't go by kind, name or page; for those, use Delete App in an app's menu. Nothing changed.")
        }
        guard !draft.layout.metrics.isPad else { throw AppUsage.Failure.pad }
        let revision = draft.revision, udid = draft.udid
        plan = [Self.line(asked)]

        step = "Checking the apps on the iPhone…"
        guard model.isConnected(udid) else { throw Refusal("Connect the iPhone, so Sator can check which apps it can delete. Nothing changed.") }
        let installed: [InstalledApp], build: String?
        do {
            installed = try await model.devices.installedApps(udid)
            build = try await model.devices.buildVersion(udid)
        } catch {
            throw Refusal(Problem(error, while: .reading, on: "phone").message)
        }
        step = "Looking up which apps you use…"
        let history = try await AppUsage.history(build: build ?? "", installed: Set(installed.map(\.bundleID)))
        try Task.checkCancellation()
        guard model.stillCurrent(draft, revision) else {
            throw Refusal("The layout changed while this was working. Try it again.")
        }
        try queue(asked, from: installed, opens: history.opens, model: model, draft: draft)
    }

    /// Picks the apps and puts them in To Delete. Apart from reading the phone and its app use, so
    /// tests can check which apps stay.
    func queue(_ asked: DeletionRequest, from installed: [InstalledApp], opens: [String: Int],
               model: AppModel, draft: Draft) throws {
        let layout = draft.layout
        let placed = (layout.pages.flatMap(\.entries) + layout.parked).outOfFolders.filter(\.isDeletable)
        let positions = Dictionary(placed.enumerated().compactMap { i, entry in entry.appID.map { ($0, i) } }) { first, _ in first }
        let keeping = try appsToKeep(asked, installed: installed, placed: placed, model: model, draft: draft)
        let chosen = asked.pick(from: installed, opens: opens, positions: positions, keeping: keeping)
        guard !chosen.isEmpty else { throw Refusal("No app fits that and can be deleted. Nothing changed.") }

        model.installed[draft.udid] = installed
        let notes = Dictionary(uniqueKeysWithValues: chosen.map { id in
            let opens = opens[id] ?? 0
            return (id, opens == 0 ? "Not opened in 4 weeks" : "Opened \(opens)× in 4 weeks")
        })
        let queued = draft.edit(notes: notes) { layout in
            for id in chosen {
                // Every copy of an app goes with it.
                let copies = placed.filter { $0.appID == id }.map(\.id)
                if copies.isEmpty {
                    try layout.add(model.libraryItems([id], draft: draft), to: .end(.toDelete))
                } else {
                    try layout.move(copies, to: .end(.toDelete))
                }
            }
        }
        guard queued else {
            problem = draft.message
            draft.message = nil
            return
        }
        draft.message = "\(chosen.count) \(chosen.count == 1 ? "app is" : "apps are") in To Delete. Drag out any you want to keep; nothing is deleted until you apply and confirm."
        if model.smartArrange === self { model.smartArrange = nil }
    }

    /// The apps that stay however little they're used: the dock's, ones in To Delete already, ones
    /// installed lately, and the ones the request leaves out.
    private func appsToKeep(_ asked: DeletionRequest, installed: [InstalledApp], placed: [EditableLayout.Entry],
                            model: AppModel, draft: Draft) throws -> Set<String> {
        let layout = draft.layout, udid = draft.udid
        // The dock as it is in the draft, was at the start, and is on the phone as last read.
        guard let latest = model.layouts.history[udid]?.first(where: { !$0.imported }).flatMap(model.layouts.layout) else {
            throw Refusal("Sator can't read the last layout it saved from the iPhone, so it can't tell which apps are in the dock. Refresh and try again. Nothing changed.")
        }
        let docks = draft.base.dock + latest.dock
        var keeping = Set(layout.dock.outOfFolders.compactMap(\.appID))
        for item in docks + docks.flatMap({ ($0.kind.folderPages ?? []).flatMap { $0 } }) {
            switch item.kind {
            case .app(let id), .offloadedApp(let id): keeping.insert(id)
            default: break
            }
        }
        keeping.formUnion(layout.toDelete.compactMap(\.appID))
        keeping.formUnion(model.inbox.recentlyInstalled(udid, among: installed.map(\.bundleID)))
        if let exceptions = asked.exceptions {
            let names = model.appNames(draft)
            let titled = installed.map { app in (id: app.bundleID, title: DeletionRequest.title(app.name ?? names[app.bundleID] ?? app.bundleID)) }
                + placed.compactMap { entry in entry.appID.map { (id: $0, title: DeletionRequest.title(model.title(entry, in: draft))) } }
            keeping.formUnion(try Self.excepted(exceptions, in: titled))
        }
        return keeping
    }

    /// The apps an "except" names, by title. Every app with one of the titles counts.
    private static func excepted<ID: Hashable>(_ names: String, in apps: [(id: ID, title: String)]) throws -> Set<ID> {
        let (kept, unknown) = DeletionRequest.excepted(names, titles: Set(apps.map(\.title)))
        if let unknown { throw Refusal("No app is named “\(unknown)”, so it can't be left out. Use its full name. Nothing changed.") }
        return Set(apps.filter { kept.contains($0.title) }.map(\.id))
    }

    /// What picking and placing look things up in.
    private struct Arranger {
        let model: AppModel
        let draft: Draft
        /// The entries that stand for apps in the App Library.
        let added: Set<Int>
    }

    /// Picks each part's apps, by entry id. Apps asked for by name or kind come first, then the
    /// ones picked by use; an app goes with the first part that takes it.
    private func pickApps(_ steps: inout [Step], layout: EditableLayout, arranger: Arranger) async throws {
        let icons = Icons(layout, added: arranger.added)
        let titled = Self.titles(icons.all, arranger)
        var taken = Set<Int>()
        let kinds = try Self.pickNamed(&steps, from: icons, titled: titled, taken: &taken, arranger: arranger)
        if !kinds.isEmpty {
            try await pickKinds(kinds, for: &steps, from: icons.onPages, taken: &taken, arranger: arranger)
        }
        if let empty = steps.first(where: { $0.part.apps == .named && $0.ids.isEmpty }) {
            throw Refusal("No apps on the Home Screen look like “\(empty.words)”. Nothing changed.")
        }

        // By use.
        guard steps.contains(where: { $0.part.apps != .named && $0.part.apps != .everything }) else { return }
        step = "Looking up which apps you use…"
        let ids = Set(icons.all.compactMap(\.appID))
        let history = try await AppUsage.bestMatch(for: ids, isPad: layout.metrics.isPad)
        // A part's exceptions are left out of that part only.
        let kept = try steps.map { step in try step.part.exceptions.map { try Self.excepted($0, in: titled) } ?? [] }
        try Self.pickLeastUsed(&steps, from: icons.onPages, history: history, kept: kept, taken: &taken)
        Self.pickMostUsed(&steps, from: icons, history: history, kept: kept, taken: &taken)
    }

    /// The icons parts pick from, by where they are.
    private struct Icons {
        let layout: EditableLayout
        let onPages: [EditableLayout.Entry]
        let dock: [EditableLayout.Entry]
        let library: [EditableLayout.Entry]

        init(_ layout: EditableLayout, added: Set<Int>) {
            self.layout = layout
            onPages = layout.pages.flatMap(\.entries).outOfFolders.filter(\.isIcon)
            dock = layout.dock.outOfFolders.filter(\.isIcon)
            library = layout.parked.filter { added.contains($0.id) }
        }

        var all: [EditableLayout.Entry] { onPages + dock + library }

        /// The ones where a part says its apps are now, or nil when it doesn't say.
        func from(_ source: RequestPart.Place?) -> [EditableLayout.Entry]? {
            switch source {
            case nil: nil
            case .dock: dock
            case .library: library
            case .pages(let pages): on(Range(pages))
            case .last: on(layout.pages.indices.suffix(1))
            case .from, .unstated: []
            }
        }

        private func on(_ pages: Range<Int>) -> [EditableLayout.Entry] {
            layout.pages[pages.clamped(to: layout.pages.indices)].flatMap(\.entries).outOfFolders.filter(\.isIcon)
        }
    }

    private static func titles(_ entries: [EditableLayout.Entry], _ arranger: Arranger) -> [(id: Int, title: String)] {
        entries.map { (id: $0.id, title: words(arranger.model.title($0, in: arranger.draft)).joined(separator: " ")) }
    }

    /// By name, wherever the app is. Returns the kinds of app the parts name instead, by the part's index.
    private static func pickNamed(_ steps: inout [Step], from icons: Icons, titled: [(id: Int, title: String)],
                                  taken: inout Set<Int>, arranger: Arranger) throws -> [Int: String] {
        var kinds: [Int: String] = [:]
        for s in steps.indices where steps[s].part.apps == .named {
            // "Maps from the dock" is only the one there.
            let there = icons.from(steps[s].part.source)
            let (ids, rest) = named(steps[s].words, in: there.map { titles($0, arranger) } ?? titled)
            steps[s].ids = ids.filter { taken.insert($0).inserted }
            if let rest {
                guard there == nil else {
                    throw Refusal("No app called “\(rest)” is where “\(steps[s].part.text)” says. This moves apps from one place only by name. Nothing changed.")
                }
                kinds[s] = rest
            }
        }
        return kinds
    }

    /// By kind, on the pages only: "social apps" shouldn't empty the dock or the App Library.
    private func pickKinds(_ kinds: [Int: String], for steps: inout [Step], from onPages: [EditableLayout.Entry],
                           taken: inout Set<Int>, arranger: Arranger) async throws {
        let model = arranger.model
        step = "Finding the apps you mean…"
        let candidates = onPages.filter { !taken.contains($0.id) && $0.appID != nil }
        let found = model.categories.known(for: candidates.compactMap(\.appID))
        let apps = candidates.map { entry in
            SmartFolders.App(id: entry.id, name: model.title(entry, in: arranger.draft), category: entry.appID.flatMap { found[$0] })
        }
        // In the order asked, so an app two parts want goes with the first.
        let kinds = kinds.sorted { $0.key < $1.key }
        // A kind that is an App Store category needs no model.
        var picked: [Int: String] = [:]
        for (_, kind) in kinds {
            guard let category = Self.category(for: kind) else { continue }
            guard candidates.compactMap(\.appID).allSatisfy(model.categories.isKnown) else { throw Self.noCategories }
            for app in apps where app.category == category && picked[app.id] == nil { picked[app.id] = kind }
        }
        let others = Set(kinds.map(\.value)).filter { Self.category(for: $0) == nil }.sorted()
        if !others.isEmpty { picked.merge(try await sort(apps.filter { picked[$0.id] == nil }, into: others)) { first, _ in first } }
        for (s, kind) in kinds {
            // Words that name no kind can get every app back.
            guard apps.count < 20 || picked.values.count(where: { $0 == kind }) * 2 <= apps.count else {
                throw Refusal("Apple Intelligence took “\(kind)” to mean most of your apps. Nothing changed. Try other words.")
            }
            steps[s].ids += apps.map(\.id).filter { picked[$0] == kind && taken.insert($0).inserted }
        }
    }

    private static func opens(_ entry: EditableLayout.Entry, _ history: AppUseHistory) -> Int {
        entry.appID.flatMap { history.opens[$0] } ?? 0
    }

    /// The apps used least, or not at all. `kept`: the apps each part leaves out.
    private static func pickLeastUsed(_ steps: inout [Step], from onPages: [EditableLayout.Entry], history: AppUseHistory,
                                      kept: [Set<Int>], taken: inout Set<Int>) throws {
        for s in steps.indices {
            let limit: Int?, unusedOnly: Bool
            switch steps[s].part.apps {
            case .leastUsed(let count): (limit, unusedOnly) = (count ?? DeletionRequest.leastUsedCount, false)
            case .notUsed(let count): (limit, unusedOnly) = (count, true)
            case .mostUsed, .everything, .named: continue
            }
            guard history.isComplete else { throw AppUsage.Failure.incomplete }
            // Between apps opened as often, the furthest from page 1 go first.
            let candidates = onPages.enumerated()
                .filter { $1.appID != nil && !taken.contains($1.id) && !kept[s].contains($1.id) && (!unusedOnly || opens($1, history) == 0) }
                .sorted { (opens($0.element, history), -$0.offset) < (opens($1.element, history), -$1.offset) }
                .map(\.element.id)
            let chosen = Set(candidates.prefix(limit ?? candidates.count))
            guard !chosen.isEmpty else { throw Refusal("No app on the Home Screen fits “\(steps[s].part.text)”. Nothing changed.") }
            steps[s].ids = onPages.map(\.id).filter(chosen.contains)
            taken.formUnion(chosen)
        }
    }

    private static func pickMostUsed(_ steps: inout [Step], from icons: Icons, history: AppUseHistory,
                                     kept: [Set<Int>], taken: inout Set<Int>) {
        for s in steps.indices {
            guard case .mostUsed(let limit) = steps[s].part.apps else { continue }
            let forDock = steps[s].part.place == .dock
            var seen = Set<String>()
            let ranked = (icons.onPages + icons.library + (forDock ? icons.dock : []))
                .filter { opens($0, history) > 0 && !taken.contains($0.id) && !kept[s].contains($0.id) }
                .sorted { opens($0, history) > opens($1, history) }
                .filter { seen.insert($0.appID ?? "").inserted }
            let room = room(for: steps[s], among: steps, ranked: ranked.count, in: icons.layout)
            steps[s].ids = ranked.prefix(max(0, min(room, limit ?? room))).map(\.id)
            taken.formUnion(steps[s].ids)
        }
    }

    /// How many of the `ranked` most used apps there's room for where a part puts them.
    private static func room(for step: Step, among steps: [Step], ranked: Int, in layout: EditableLayout) -> Int {
        var room = switch step.part.place {
        case .dock: layout.metrics.dockCount
        case .library: ranked
        default: step.part.grouping == .loose ? layout.iconRoom(on: pages(of: step) ?? 0...0) : layout.metrics.folderPageSize
        }
        // Apps asked for by name in the same place go first.
        for other in steps where other.part.apps == .named {
            switch step.part.place {
            case .library: break
            case .dock: if other.part.place == .dock { room -= other.ids.count }
            default:
                let samePlace = step.part.place == .last ? other.part.place == .last : pages(of: other) == pages(of: step)
                if samePlace { room -= other.part.grouping == .loose ? other.ids.count : 1 }
            }
        }
        return room
    }

    /// The pages a part names. The most used apps go on page 1 when it doesn't say.
    private static func pages(of step: Step) -> ClosedRange<Int>? {
        switch step.part.place {
        case .pages(let pages): pages
        case .from(let first): first...first
        case .unstated: if case .mostUsed = step.part.apps { 0...0 } else { nil }
        case .last, .dock, .library: nil
        }
    }

    /// The apps `words` names by title, and what's left of it that names none: a kind of app.
    private static func named<ID>(_ words: String, in apps: [(id: ID, title: String)]) -> (ids: [ID], rest: String?) {
        var text = " " + Self.words(words).joined(separator: " ") + " "
        var ids: [ID] = []
        // Longest first, so "Google Maps" isn't taken for Maps.
        for app in apps.sorted(by: { $0.title.count > $1.title.count }) where !app.title.isEmpty {
            // "Music apps" is a kind of app, and so is "games".
            guard app.title != "games", let range = text.range(of: " \(app.title) "),
                  !text[range.upperBound...].hasPrefix("app") else { continue }
            text.replaceSubrange(range, with: " , ")
            ids.append(app.id)
        }
        let filler: Set<String> = ["and", "the", "my", "all", "a", "app", "apps", "with", "put", "move", "only", "just", "plus"]
        guard Self.words(text).contains(where: { !filler.contains($0) }) else {
            return (ids, ids.isEmpty ? words : nil)
        }
        return (ids, ids.isEmpty ? words : Self.words(text).filter { !filler.contains($0) }.joined(separator: " "))
    }

    /// The App Store category a kind of app names, as "games" and "finance apps" do.
    private static func category(for kind: String) -> String? {
        let name = words(kind).filter { !["my", "all", "the", "app", "apps"].contains($0) }.joined(separator: " ")
        return FilingRule.categories.first { words($0).joined(separator: " ") == name || $0.lowercased() == name + "s" }
    }

    /// Which of `kinds` each app is, by entry id. Most apps are none of them.
    private func sort(_ apps: [SmartFolders.App], into kinds: [String]) async throws -> [Int: String] {
        var out: [Int: String] = [:]
        for start in stride(from: 0, to: apps.count, by: 40) {
            try Task.checkCancellation()
            let batch = Array(apps[start..<min(start + 40, apps.count)])
            step = "Finding the apps you mean (\(start + batch.count) of \(apps.count))…"
            let kind = DynamicGenerationSchema(name: "Kind", anyOf: kinds + ["None"])
            let properties = batch.indices.map { DynamicGenerationSchema.Property(name: "app\($0)", schema: kind) }
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Kinds", properties: properties), dependencies: [])
            let session = LanguageModelSession(instructions: """
                You sort the apps on an iPhone by what each app is for. \
                An app that isn't clearly one of the kinds given is None. Most apps are None.
                """)
            let response = try await session.respond(to: """
                Kinds: \(kinds.joined(separator: ", ")).

                Give each app its kind, or None.
                \(batch.indices.map { "app\($0): \(batch[$0].line)" }.joined(separator: "\n"))
                """, schema: schema, includeSchemaInPrompt: false, options: Self.greedy)
            for (i, app) in batch.enumerated() {
                if let kind = try? response.content.value(String.self, forProperty: "app\(i)"), kind != "None" { out[app.id] = kind }
            }
        }
        return out
    }

    /// Puts each part's apps where it says. Returns how many items the pages had no room for, and
    /// the first page asked for that ended up as another, since empty pages before it go.
    private func place(_ steps: [Step], in layout: inout EditableLayout,
                       arranger: Arranger) async throws -> (parked: Int, moved: (asked: Int, got: Int)?) {
        var groups: [PageGroup] = []
        var last = -1
        for step in steps { last = max(last, Self.pages(of: step)?.upperBound ?? -1) }
        for step in steps where step.part.apps != .everything && !step.ids.isEmpty {
            switch step.part.place {
            case .library:
                toLibrary(step.ids, in: &layout)
            case .dock:
                let moved = try toDock(step.ids, in: &layout)
                if !moved.isEmpty, !steps.contains(where: { $0.part.apps == .everything }) {
                    groups.append(PageGroup(moved, pages: nil))
                }
            case .pages, .from, .last, .unstated:
                let pages = Self.pages(for: step, after: &last, in: layout)
                let ids = try await arrange(step, in: &layout, arranger: arranger)
                groups.append(PageGroup(ids, pages: pages, only: step.part.only))
            }
        }
        guard let rest = steps.first(where: { $0.part.apps == .everything }) else {
            let parked = groups.isEmpty ? 0 : layout.layOut(groups)
            return (parked, Self.moved(groups, in: layout))
        }
        return try await place(rest: rest, after: groups, in: &layout, arranger: arranger)
    }

    /// The first page asked for that ended up as another.
    private static func moved(_ groups: [PageGroup], in layout: EditableLayout) -> (asked: Int, got: Int)? {
        groups.lazy.compactMap { group in
            guard let pages = group.pages, let first = group.ids.first, case .page(let p, _)? = layout.spot(of: first),
                  !pages.contains(p) else { return nil }
            return (pages.lowerBound, p)
        }.first
    }

    /// The pages a part's items go on, or nil for the last one. `last` is the last page named so far.
    private static func pages(for step: Step, after last: inout Int, in layout: EditableLayout) -> ClosedRange<Int>? {
        if let pages = pages(of: step) { return pages }
        guard step.part.place == .unstated else { return nil }
        // A folder is made where its first app is; anything else goes after the pages named.
        if step.part.grouping != .loose, last < 0 {
            let p = layout.pages.firstIndex { page in page.entries.contains { entry in
                step.ids.contains(entry.id) || entry.contents.contains { step.ids.contains($0.id) }
            } } ?? 0
            return p...p
        }
        last += 1
        return last...last
    }

    /// Puts apps in the dock. They go first, and what was there keeps the spots that are left.
    /// Returns what had to leave it, which waits in Parking.
    private func toDock(_ ids: [Int], in layout: inout EditableLayout) throws -> [Int] {
        let ids = Array(ids.prefix(layout.metrics.dockCount))
        let others = layout.dock.map(\.id).filter { !ids.contains($0) }
        let moved = Array(others.dropFirst(layout.metrics.dockCount - ids.count))
        try layout.move(moved, to: .end(.parked))
        try layout.move(ids, to: layout.dock.first { !ids.contains($0.id) }.map { .before($0.id) } ?? .end(.dock))
        return moved
    }

    /// Puts what no other part took where `rest` says, and lays out the pages with the other parts' `groups`.
    private func place(rest: Step, after groups: [PageGroup], in layout: inout EditableLayout,
                       arranger: Arranger) async throws -> (parked: Int, moved: (asked: Int, got: Int)?) {
        var rest = rest
        let grouped = Set(groups.flatMap(\.ids))
        let others = layout.pages.flatMap(\.entries).filter { !$0.isWidget && !grouped.contains($0.id) }
        // What a full dock let go of goes with the rest.
        let fromDock = layout.parked.filter { entry in
            !grouped.contains(entry.id) && !arranger.added.contains(entry.id) && arranger.draft.layout.dock.contains { $0.id == entry.id }
        }
        rest.ids = (fromDock + others).map(\.id)
        if rest.part.place == .library {
            toLibrary(rest.ids, in: &layout)
            let parked = layout.layOut(groups, rest: fromDock.map(\.id))
            return (parked, Self.moved(groups, in: layout))
        }
        let ids = try await arrange(rest, in: &layout, arranger: arranger)
        let from = switch rest.part.place {
        case .pages(let pages): pages.lowerBound
        case .from(let first): first
        default: 0
        }
        var on: ClosedRange<Int>?
        if case .pages(let pages) = rest.part.place { on = pages }
        let parked = layout.layOut(groups, rest: ids, restFrom: from, restOn: on)
        return (parked, Self.moved(groups, in: layout))
    }

    /// Apps, and folders of apps, go to the App Library. Web clips can't, so they stay.
    private func toLibrary(_ ids: [Int], in layout: inout EditableLayout) {
        layout.remove(ids.compactMap(layout.entry).flatMap { entry in
            guard entry.isFolder else { return entry.appID == nil ? [] : [entry.id] }
            let apps = entry.contents.filter { $0.appID != nil }
            return apps.count == entry.contents.count ? [entry.id] : apps.map(\.id)
        })
    }

    /// Makes the folders a part asks for and sorts its items. The items wait in Parking, and
    /// their ids come back in order.
    private func arrange(_ step: Step, in layout: inout EditableLayout, arranger: Arranger) async throws -> [Int] {
        let model = arranger.model, draft = arranger.draft
        try layout.move(step.ids, to: .end(.parked))
        let ids = try await group(step, in: &layout, arranger: arranger)
        let order: ArrangeOrder? = switch step.part.order {
        case .asIs: nil
        case .name: .name
        case .color: .color
        case .category: .category
        case .usage: .usage
        }
        guard let order else { return ids }
        guard let sorted = await model.ordering(ids.compactMap(layout.entry), by: order, draft: draft) else {
            // It put why in the window, behind this sheet.
            let access = model.needsFullDiskAccess
            model.needsFullDiskAccess = false
            draft.message = nil
            if order == .category { throw Self.noCategories }
            throw access ? AppUsage.Failure.needsFullDiskAccess : .notSynced
        }
        return ids.compactMap(layout.entry).sorted(by: sorted).map(\.id)
    }

    /// Puts a part's items in folders or takes them out, as it says.
    private func group(_ step: Step, in layout: inout EditableLayout, arranger: Arranger) async throws -> [Int] {
        var ids = step.ids
        switch step.part.grouping {
        case .loose:
            break
        case .outOfFolders:
            ids = ids.compactMap(layout.entry).outOfFolders.map(\.id)
            try layout.move(ids, to: .end(.parked))
        case .oneFolder:
            let apps = ids.compactMap(layout.entry).outOfFolders.filter(\.isIcon).map(\.id)
            try layout.move(apps, to: .end(.parked))
            let name = Self.folderName(for: step)
            let isNamed = { (entry: EditableLayout.Entry) in entry.isFolder && entry.item.displayName?.caseInsensitiveCompare(name) == .orderedSame }
            if let folder = layout.pages.flatMap(\.entries).first(where: isNamed)?.id {
                try layout.move(apps, to: .end(.folder(folder, page: nil)))
                ids = [folder]
            } else {
                ids = [try layout.makeFolder(named: name, from: apps)]
            }
        case .folders:
            ids = try await makeFolders(of: ids, byCategory: step.part.order == .category, in: &layout, arranger: arranger)
        }
        return ids
    }

    private static func folderName(for step: Step) -> String {
        if !step.folderName.isEmpty, step.folderName.count <= 30 { return step.folderName }
        if case .mostUsed = step.part.apps { return "Most Used" }
        let words = words(step.words).filter { !["my", "the", "all", "app", "apps", "put", "move"].contains($0) }.prefix(3)
        return words.isEmpty ? "Folder" : words.joined(separator: " ").capitalized
    }

    /// Puts the loose apps among `ids` in folders, joining the folders among them where one
    /// fits. Every app gets a folder, except when none can be found for it.
    private func makeFolders(of ids: [Int], byCategory: Bool, in layout: inout EditableLayout, arranger: Arranger) async throws -> [Int] {
        let model = arranger.model, draft = arranger.draft
        let entries = ids.compactMap(layout.entry)
        let loose = entries.filter { $0.appID != nil }
        guard !loose.isEmpty else { return ids }
        let found = model.categories.known(for: loose.compactMap(\.appID))
        let existing = entries.filter(\.isFolder)
        func folder(_ name: String) -> Int? {
            existing.first { $0.item.displayName?.caseInsensitiveCompare(name) == .orderedSame }?.id
        }
        var names: [String]
        var choices: [Int: String]
        if byCategory {
            choices = Dictionary(loose.compactMap { entry in entry.appID.flatMap { found[$0] }.map { (entry.id, $0) } }) { first, _ in first }
            names = Array(Set(choices.values)).sorted()
        } else {
            let apps = loose.map { entry in
                SmartFolders.App(id: entry.id, name: model.title(entry, in: draft), category: entry.appID.flatMap { found[$0] })
            }
            let folders = SmartFolders(pages: [])
            self.folders = folders
            defer { self.folders = nil }
            guard let chosen = try await folders.choose(for: apps, existing: existing.compactMap(\.item.displayName)) else {
                throw Refusal("Apple Intelligence didn't suggest any folders. Try again, or say which ones you want.")
            }
            (names, choices) = chosen
            // An app left over goes where the most apps of its category went.
            func isUsed(_ name: String) -> Bool { folder(name) != nil || choices.values.count { $0 == name } >= 2 }
            let settled = choices.filter { isUsed($0.value) }
            let category = Dictionary(apps.map { ($0.id, $0.category) }) { first, _ in first }
            for app in apps where settled[app.id] == nil {
                let same = settled.filter { app.category != nil && category[$0.key] == app.category }.values
                let counts = Dictionary(grouping: same) { $0 }.mapValues(\.count)
                choices[app.id] = counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? app.category ?? choices[app.id]
            }
            names += Set(choices.values).subtracting(names).sorted()
        }
        var made: [Int] = []
        for name in names {
            let apps = loose.map(\.id).filter { choices[$0] == name }
            guard !apps.isEmpty else { continue }
            if let folder = folder(name) {
                try layout.move(apps, to: .end(.folder(folder, page: nil)))
            } else {
                made.append(try layout.makeFolder(named: name, from: apps))
            }
        }
        // The folders that were there, the new ones, then what has none, such as web clips.
        let alone = entries.filter { !$0.isFolder && choices[$0.id] == nil }.map(\.id)
        return existing.map(\.id) + made + alone
    }

    // MARK: - saying what it understood

    private static func line(_ step: Step, alone: Bool) -> String {
        let exceptions = step.part.exceptions.map { "except \($0)" }
        return ([apps(step, alone: alone)] + [exceptions, grouping(step), order(step), place(step, alone: alone)].compactMap { $0 })
            .joined(separator: " ")
    }

    private static func apps(_ step: Step, alone: Bool) -> String {
        switch step.part.apps {
        case .mostUsed(let count): count.map { "Your \($0) most used apps" } ?? "Your most used apps"
        case .leastUsed(let count): "Your \(count ?? DeletionRequest.leastUsedCount) least used apps"
        case .notUsed(let count): count.map { "\($0) apps not opened in four weeks" } ?? "Apps not opened in four weeks"
        case .everything: alone ? "All apps" : "All other apps"
        case .named: step.words.prefix(1).uppercased() + step.words.dropFirst()
        }
    }

    private static func grouping(_ step: Step) -> String? {
        switch step.part.grouping {
        case .loose: nil
        case .folders: "in folders"
        case .oneFolder: "in a “\(folderName(for: step))” folder"
        case .outOfFolders: "out of folders"
        }
    }

    private static func order(_ step: Step) -> String? {
        switch step.part.order {
        case .asIs: nil
        case .name: "by name"
        case .color: "by color"
        case .category: "by App Store category"
        case .usage: "by most used"
        }
    }

    private static func place(_ step: Step, alone: Bool) -> String? {
        switch step.part.place {
        case .pages(let p) where p.count == 1: "on page \(p.lowerBound + 1)"
        case .pages(let p): "on pages \(p.lowerBound + 1) to \(p.upperBound + 1)"
        case .from(let p): "from page \(p + 1) on"
        case .last: "on the last page"
        case .dock: "in the dock"
        case .library: "in the App Library"
        case .unstated: if case .mostUsed = step.part.apps { "on page 1" } else { alone || step.part.grouping == .oneFolder ? nil : "on the other pages" }
        }
    }

    private static func line(_ asked: DeletionRequest) -> String {
        let group = asked.unusedOnly
            ? (asked.count.map { "\($0) apps" } ?? "Apps") + " not opened in four weeks"
            : asked.count == 1 ? "Your least used app" : "Your \(asked.count ?? DeletionRequest.leastUsedCount) least used apps"
        return group + (asked.exceptions.map { " except \($0)" } ?? "") + " in To Delete"
    }
}

private extension [EditableLayout.Entry] {
    /// These, with what's in a folder instead of the folder.
    var outOfFolders: [EditableLayout.Entry] {
        flatMap { $0.isFolder ? $0.contents : [$0] }
    }
}

/// Takes the request, then arranges the draft, showing what it understood and where it's got to.
struct SmartArrangeSheet: View {
    let model: AppModel
    let draft: Draft
    @Bindable var run: SmartArrange

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetTitle(title: "Arrange with Apple Intelligence", symbol: "wand.and.stars", color: .indigo)
            Text("Say which apps go where: pages, folders, the dock or the App Library. Or ask for just “delete my 10 least used apps” to put them in To Delete. Widgets stay on their pages. Apple Intelligence runs on this Mac, and Undo takes it back.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Most used apps on the first 2 pages, and the rest in folders after that", text: $run.request, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.title3)
                .lineLimit(2...5)
                .padding(12)
                .background(.quinary, in: .rect(cornerRadius: 12, style: .continuous))
                .disabled(run.isRunning)
                .onSubmit { run.start(model: model, draft: draft) }
            if !run.plan.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(run.plan.enumerated()), id: \.offset) { Text("• \($0.element)") }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let reason = SmartFolders.unavailableReason ?? run.problem {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if run.needsFullDiskAccess {
                    Text("Turn on Sator under Full Disk Access, then open Sator again.").foregroundStyle(.secondary)
                    Button("Open System Settings") { AppUsage.openFullDiskAccessSettings() }
                }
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
                    model.smartArrange = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("Arrange") { run.start(model: model, draft: draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(run.isRunning || run.request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || SmartFolders.unavailableReason != nil)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
