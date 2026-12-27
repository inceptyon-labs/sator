import Testing
@testable import LayoutEngine

@Test(arguments: [
    ("most used apps on the first 2 pages", .mostUsed(nil), .pages(0...1), .loose, .asIs),
    ("the rest organized into folders for the rest of the pages", .everything, .unstated, .folders, .asIs),
    ("20 most used apps on page one", .mostUsed(20), .pages(0...0), .loose, .asIs),
    ("I'd like the stuff I use every day up front", .mostUsed(nil), .pages(0...0), .loose, .asIs),
    ("Move \"Hide and Seek\" to page 2", .named, .pages(1...1), .loose, .asIs),
    ("news in a folder called Daily Dock on page 2", .named, .pages(1...1), .oneFolder, .asIs),
    ("most used on pages 1, 2 and 3", .mostUsed(nil), .pages(0...2), .loose, .asIs),
    ("page 1, 20 most used apps", .mostUsed(20), .pages(0...0), .loose, .asIs),
    ("hide apps I haven't opened in the last month", .notUsed(nil), .library, .loose, .asIs),
    ("my most used apps on page 2 and sort them alphabetically", .mostUsed(nil), .pages(1...1), .loose, .name),
    ("page 1 most used", .mostUsed(nil), .pages(0...0), .loose, .asIs),
    ("page 1 my 20 most used", .mostUsed(20), .pages(0...0), .loose, .asIs),
    ("my top five apps in the dock", .mostUsed(5), .dock, .loose, .asIs),
    ("games on page 3", .named, .pages(2...2), .loose, .asIs),
    ("second page work stuff", .named, .pages(1...1), .loose, .asIs),
    ("travel apps on pages 2 to 4", .named, .pages(1...3), .loose, .asIs),
    ("games last", .named, .last, .loose, .asIs),
    ("put my golf apps together in a folder on page 1", .named, .pages(0...0), .oneFolder, .asIs),
    ("everything else in folders after page 2", .everything, .from(2), .folders, .asIs),
    ("the rest from page 3 on", .everything, .from(2), .loose, .asIs),
    ("move apps I never use to the app library", .notUsed(nil), .library, .loose, .asIs),
    ("hide what I don’t use", .notUsed(nil), .library, .loose, .asIs),
    ("move my 20 least used apps to the app library", .leastUsed(20), .library, .loose, .asIs),
    ("hide the bottom ten most used", .leastUsed(10), .library, .loose, .asIs),
    ("hide twelve apps I haven't opened in 4 weeks", .notUsed(12), .library, .loose, .asIs),
    ("Move Maps from the dock to page 1", .named, .pages(0...0), .loose, .asIs),
    ("most used apps at the bottom of page 1", .mostUsed(nil), .pages(0...0), .loose, .asIs),
    ("remove TikTok and Instagram from my home screen", .named, .library, .loose, .asIs),
    ("then everything else alphabetically", .everything, .unstated, .loose, .name),
    ("sort everything by color", .everything, .unstated, .loose, .color),
    ("sort everything by most used", .everything, .unstated, .loose, .usage),
    ("group everything by category", .everything, .unstated, .folders, .category),
    ("take everything out of folders", .everything, .unstated, .outOfFolders, .asIs),
] as [(String, RequestPart.Apps, RequestPart.Place, RequestPart.Grouping, RequestPart.Order)])
func readsAPartOfARequest(text: String, apps: RequestPart.Apps, place: RequestPart.Place,
                          grouping: RequestPart.Grouping, order: RequestPart.Order) {
    let part = RequestPart(text)
    #expect(part.apps == apps)
    #expect(part.place == place)
    #expect(part.grouping == grouping)
    #expect(part.order == order)
    #expect(part.issue == nil)
}

@Test(arguments: [
    ("make the weather widget bigger", .notPlacing),
    ("delete all my games", .notPlacing),
    ("don't touch page 1", .negated),
    ("leave the dock alone", .negated),
    ("don't hide the apps I never use", .negated),
    ("hide apps I haven't used in six months", .otherTime),
    ("hide apps I haven't used in 30 days", .otherTime),
    ("everything except Safari in folders", .exceptions),
    ("hide unused games", .narrowed("games")),
    ("my most used social apps on page 1", .narrowed("social")),
    ("the rest of my games on page 2", .narrowed("games")),
    ("hide 0 apps I never use", .narrowed("0")),
    ("hide apps I haven't opened in the last 7 days", .otherTime),
    ("hide apps I didn't use today", .otherTime),
    ("only games on pages 1 and 3", .pagesApart),
    ("games on pages 1, 2 and 4", .pagesApart),
    ("put my top five apps in a folder in the dock", .dockFolder),
    ("put all apps in the dock", .place),
    ("remove the apps I never use from the dock", .place),
    ("remove Maps from the dock", .place),
    ("hide apps I haven't opened in a year", .otherTime),
] as [(String, RequestPart.Issue)])
func saysWhyAPartCantBeDone(text: String, issue: RequestPart.Issue) {
    #expect(RequestPart(text).issue == issue)
}

@Test func findsAppsNamedBesideTheMostUsed() {
    #expect(RequestPart("5 most used apps and Maps on page 1").alsoNamed == ["Maps"])
    #expect(RequestPart("my favorites, Apple Music and games on page 2").alsoNamed == ["Apple Music", "games"])
    #expect(RequestPart("most used apps on pages 1 and 2").alsoNamed == [])
    #expect(RequestPart("most used and favorite apps on the first and second page").alsoNamed == [])
}

@Test func readsWhatAPartLeavesOut() {
    #expect(RequestPart("hide apps I never use except Delta and Waze").exceptions == "delta and waze")
    #expect(RequestPart("my most used apps except Safari on page 1").exceptions == "safari")
    #expect(RequestPart("hide unused apps except Capital One").exceptions == "capital one")
    #expect(RequestPart("only social on page 1").only)
    #expect(RequestPart("Maps from the dock to page 1").source == .dock)
    #expect(RequestPart("Maps from page 3 to page 1").source == .pages(2...2))
    #expect(RequestPart("Maps from the app library to page 1").source == .library)
    #expect(RequestPart("Maps to page 1").source == nil)
}

@Test func partsHaveToSayWhatTheRequestSays() {
    let request = "I want my 20 most used apps on page 1, games on page 2 and hide the rest"
    #expect(RequestPart.covers(request, ["my 20 most used apps on page 1", "games on page 2", "hide the rest"]))
    #expect(!RequestPart.covers(request, ["my 20 most used apps on page 1", "games on page 2"]))
    #expect(!RequestPart.covers(request, ["my most used apps on page 1", "games on page 2", "hide the rest"]))
    #expect(!RequestPart.covers(request, ["my 20 most used apps on page 1", "games on page 2", "hide the rest", "hide the rest"]))
    #expect(!RequestPart.covers("put all apps in the dock", ["Maps, Notes and Books in the dock", "hide everything else"]))
    #expect(!RequestPart.covers("everything by name", []))
    #expect(!RequestPart.covers("Move “Hide and Seek” to page 2, Maps to page 3", ["Move Hide and Seek to page 2", "Maps to page 3"]))
    #expect(RequestPart.covers("Move “Hide and Seek” to page 2, Maps to page 3", ["Move \"Hide and Seek\" to page 2", "Maps to page 3"]))
    #expect(RequestPart.covers("favorites and Clock on page 2", ["favorites on page 2", "Clock on page 2"]))
    #expect(!RequestPart.covers("Page 1 Maps and Notes, page 2 Music", ["Page 1 Music", "Page 2 Maps and Notes"]))
    #expect(!RequestPart.covers("games on page 1, social on page 2", ["games on page 2", "social on page 1"]))
}

@Test(arguments: [
    ("games on page 3", ["games on page 3"]),
    ("Phone, Messages, Safari and Music in the dock", ["Phone, Messages, Safari and Music in the dock"]),
    ("most used apps on the first 2 pages and the rest organized into folders for the rest of the pages",
     ["most used apps on the first 2 pages", "the rest organized into folders for the rest of the pages"]),
    ("put Maps, Waze and Uber in a folder called Getting Around on page 2, hide the apps I don't use",
     ["put Maps, Waze and Uber in a folder called Getting Around on page 2", "hide the apps I don't use"]),
    ("my most used on pages 1 and 2, then everything else by name, please", ["my most used on pages 1 and 2", "everything else by name"]),
    ("banking on page 2 but keep Chase in the dock", ["banking on page 2", "keep Chase in the dock"]),
    ("hide apps I never use but keep Signal", ["hide apps I never use but keep Signal"]),
    ("games on page 2, hide apps I never use except Delta and Waze", ["games on page 2", "hide apps I never use except Delta and Waze"]),
    ("5 most used apps and Maps on page 1", ["5 most used apps and Maps on page 1"]),
    ("page 1 social and news, page 2 work, hide the rest", ["page 1 social and news", "page 2 work", "hide the rest"]),
    ("Move \"Hide and Seek\" to page 2 and Maps to page 3", ["Move \"Hide and Seek\" to page 2", "Maps to page 3"]),
    ("Put my most used apps on page 2 and sort them alphabetically, hide the rest",
     ["Put my most used apps on page 2 and sort them alphabetically", "hide the rest"]),
    ("page 2 most used and sort them by name, page 3 games", ["page 2 most used and sort them by name", "page 3 games"]),
    ("Maps, Waze and Uber", ["Maps, Waze and Uber"]),
    // The words don't settle these.
    ("Move \"Hide and Seek to page 2 and Maps to page 3", nil),
    ("games on page 2 and page 3 social", nil),
    ("page 1 social, travel and games last", nil),
    ("games on page 2 and put them in the dock", nil),
    ("games on page 2 in a folder called Arts and Crafts and news on page 3", nil),
    ("golf in a folder and banking on page 2", nil),
    ("games on page 2 and social", nil),
] as [(String, [String]?)])
func cutsARequestWhereItsWordsDo(request: String, parts: [String]?) {
    #expect(RequestPart.split(request) == parts)
}
