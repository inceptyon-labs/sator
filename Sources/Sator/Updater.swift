import Foundation
import Observation
import Sparkle

/// Sparkle updates. Development builds carry no SUPublicEDKey, so the updater stays off there.
@MainActor @Observable
final class Updater: NSObject {
    @ObservationIgnored private var controller: SPUStandardUpdaterController?

    /// A version a scheduled check found, for the menu to offer.
    private(set) var newVersion: String?
    /// It was found since the menu was last opened.
    var hasUnseenVersion = false

    override init() {
        super.init()
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        guard key?.isEmpty == false else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
    }

    var isAvailable: Bool { controller != nil }

    /// Also shows the update a scheduled check found.
    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

/// Sator is usually in the background, where Sparkle opens its window behind the other apps' windows.
/// The menu and its icon show the update then instead.
extension Updater: @MainActor SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        newVersion = update.displayVersionString
        hasUnseenVersion = true
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        forget()
    }

    func standardUserDriverWillFinishUpdateSession() {
        forget()
    }

    private func forget() {
        newVersion = nil
        hasUnseenVersion = false
    }
}
