import Foundation
import Testing
@testable import LayoutEngine

@Test(arguments: [
    ("delete my 20 least used apps", 20, false, nil),
    ("Please delete 20 of my least used apps.", 20, false, nil),
    ("delete my least used apps", 10, false, nil),
    ("delete my least used app", 1, false, nil),
    ("delete my twenty least-used apps", 20, false, nil),
    ("queue for delete the bottom most used", 10, false, nil),
    ("queue the bottom 5 most used apps for deletion", 5, false, nil),
    ("put the 3 apps I use least in To Delete", 3, false, nil),
    ("delete the apps I never use", nil, true, nil),
    ("queue the apps I never use for deletion", nil, true, nil),
    ("uninstall 15 apps I haven’t opened in the last 4 weeks", 15, true, nil),
    ("delete all unused apps except Delta and Waze", nil, true, "delta and waze"),
    ("queue the apps I never use, except Signal for deletion", nil, true, "signal"),
    ("delete apps I never use but keep Signal", nil, true, "signal"),
    ("delete any app I never use", nil, true, nil),
] as [(String, Int?, Bool, String?)])
func readsADeletion(text: String, count: Int?, unusedOnly: Bool, exceptions: String?) throws {
    let request = try #require(DeletionRequest(text))
    #expect(request.count == count)
    #expect(request.unusedOnly == unusedOnly)
    #expect(request.exceptions == exceptions)
    #expect(DeletionRequest.isMentioned(in: text))
}

@Test(arguments: [
    "don't delete the apps I never use", "Don’t queue apps I never use for deletion", "don't ever delete apps I never use",
    "never delete my least used apps", "hide the apps I don't use, don't delete them", "hide apps I never use instead of deleting them",
    "delete 0 apps I never use", "delete my zero least used apps", "delete my umpteen least used apps",
    "delete unused games", "delete my 5 least used games", "delete all my games", "delete apps I never use on page 3",
    "delete apps I never use from the dock", "delete the apps I never use and TikTok", "delete my 10 most used apps",
    "delete everything", "delete all my apps", "delete TikTok", "delete apps I haven't used in 6 months",
    "delete apps I haven't used in 30 days", "delete apps I rarely use", "delete apps I don't use much",
    "delete the unused app", "delete the app I never use", "permanently remove TikTok from my iPhone", "remove unused apps from my phone",
    "get rid of the apps I never use", "get rid of TikTok from my iPhone, then put the rest in folders", "get rid of TikTok and put the rest in folders",
    "wipe my unused apps",
    "most used on page 1 and delete my 15 least used apps", "delete my 5 least used apps, delete my 5 least used apps",
])
func anythingElseAboutDeletingIsNoRequest(text: String) {
    #expect(DeletionRequest(text) == nil)
    #expect(DeletionRequest.isMentioned(in: text))
}

@Test func queuesTheLeastUsedAppsThatCanGo() throws {
    func app(_ id: String, _ type: InstalledApp.AppType = .user, offloaded: Bool = false, hidden: Bool = false) -> InstalledApp {
        InstalledApp(bundleID: id, name: nil, type: type, isOffloaded: offloaded, isHidden: hidden)
    }
    let installed = [app("page1"), app("page1"), app("page5"), app("library"), app("offloaded", offloaded: true), app("once"), app("often"), app("dock"),
                     app("system", .system), app("com.apple.Keynote"), app("odd", .missing), app("hidden", hidden: true)]
    let opens = ["once": 1, "often": 50]
    let positions = ["page1": 0, "offloaded": 1, "often": 2, "once": 3, "page5": 90]
    func pick(_ text: String) throws -> [String] {
        try #require(DeletionRequest(text)).pick(from: installed, opens: opens, positions: positions, keeping: ["dock"])
    }
    #expect(try pick("delete the apps I never use") == ["offloaded", "library", "page5", "page1"])
    #expect(try pick("delete 2 unused apps") == ["offloaded", "library"])
    #expect(try pick("delete my 5 least used apps") == ["offloaded", "library", "page5", "page1", "once"])
    #expect(try pick("delete my 50 least used apps").last == "often")
}

@Test(arguments: [
    ("signal", ["signal"], nil),
    ("signal, delta", ["signal", "delta", "signal delta"], nil),
    ("the delta app and food & drink", ["delta", "food drink"], nil),
    ("arts and crafts", ["arts and crafts"], nil),
    ("the nhs app", ["nhs", "nhs app"], nil),
    ("delta, and move maps", ["delta"], "move maps"),
    ("games", [], "games"),
    ("music apps", [], "music apps"),
] as [(String, Set<String>, String?)])
func keepsEveryAppAnExceptionCouldMean(names: String, kept: Set<String>, unknown: String?) {
    let titles = Set(["Signal", "Delta", "Signal Delta", "Food & Drink", "Arts and Crafts", "Maps", "Games", "Music", "NHS", "NHS App"].map(DeletionRequest.title))
    let found = DeletionRequest.excepted(names, titles: titles)
    #expect(found.kept == kept)
    #expect(found.unknown == unknown)
}

@Test func takingAppsOffTheHomeScreenIsntDeleting() {
    #expect(!DeletionRequest.isMentioned(in: "get rid of the folders and hide the rest"))
    #expect(!DeletionRequest.isMentioned(in: "remove TikTok from my home screen"))
}
