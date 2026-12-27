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
    private(set) var lastCheck: Date?
    var checksAutomatically = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyChecksForUpdates != checksAutomatically else { return }
            updater.automaticallyChecksForUpdates = checksAutomatically
        }
    }

    override init() {
        super.init()
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        guard key?.isEmpty == false else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        lastCheck = controller.updater.lastUpdateCheckDate
    }

    var isAvailable: Bool { controller != nil }

    /// Also shows the update a scheduled check found.
    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

extension Updater: @MainActor SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        lastCheck = updater.lastUpdateCheckDate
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
