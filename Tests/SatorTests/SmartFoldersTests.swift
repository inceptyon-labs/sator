import FoundationModels
import Testing
@testable import Sator

/// macOS 27 throws other errors than macOS 26 for the same problems.
@available(macOS 27.0, *)
@MainActor
@Test func aModelErrorSaysWhatToDo() {
    let context = LanguageModelSession.GenerationError.Context(debugDescription: "")
    let tooMuch: [any Error] = [
        LanguageModelError.contextSizeExceeded(.init(contextSize: 4096, tokenCount: 9000, debugDescription: "")),
        LanguageModelSession.GenerationError.exceededContextWindowSize(context)
    ]
    let notReady: [any Error] = [
        SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "")),
        LanguageModelSession.GenerationError.assetsUnavailable(context)
    ]
    for error in tooMuch { #expect(SmartFolders.message(for: error).contains("Try fewer apps")) }
    for error in notReady { #expect(SmartFolders.message(for: error).contains("isn't ready")) }
}
