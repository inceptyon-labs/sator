import DeviceService

/// An error as the window shows it: a sentence saying what happened and what to do, and the
/// technical text, when there is any, for a Details disclosure.
struct Problem {
    enum Stage {
        case reading, preparing, applying, pairing
    }

    let message: String
    let details: String?

    init(_ message: String) {
        self.message = message
        details = nil
    }

    /// `noun`: what to call the device, "phone" or "iPad".
    init(_ error: Error, while stage: Stage, on noun: String) {
        if let error = error as? DeviceServiceError {
            // Sator's own errors are written for people already.
            message = error.description
            details = nil
            return
        }
        details = String(describing: error)
        let reach = "Keep the \(noun) unlocked and on the same Wi-Fi as this Mac, or connect the cable."
        switch stage {
        case .reading:
            message = "Couldn't read the \(noun). \(reach)"
        case .preparing:
            message = "Couldn't reach the \(noun), so nothing was changed. \(reach)"
        case .applying:
            message = "The connection to the \(noun) failed during Apply. The layout from before is saved in history. Read the \(noun) to see what it shows now."
        case .pairing:
            message = "Pairing didn't finish. Unlock the \(noun), tap Trust if it asks, and try again."
        }
    }
}
