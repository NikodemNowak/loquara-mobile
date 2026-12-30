import AppIntents
import Foundation

/// For the Action Button, Control Center, Lock Screen and Shortcuts.
///
/// Compiled into both the app and the widget extension: iOS only honours `openAppWhenRun` for a
/// control when the app contains the same intent.
///
/// `perform()` may run while the app is still inactive, when iOS refuses to start the microphone. So
/// it only leaves a request, which the app takes once it is active.
struct ToggleDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "intent_ios_dictate"
    static let description = IntentDescription("intent_ios_dictate_body")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        SharedState.group.toggleRequest.leave()
        NotificationCenter.default.post(name: .toggleRequested, object: nil)
        return .result()
    }
}

/// Buttons of the Live Activity. They reach the recording app the same way the keyboard does.
struct FinishDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "record_finish"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        DarwinNotification.finishRequested.post()
        return .result()
    }
}

struct DiscardDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "record_discard"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        DarwinNotification.discardRequested.post()
        return .result()
    }
}

extension Notification.Name {
    /// Within the app: an App Intent left a toggle request.
    static let toggleRequested = Notification.Name("io.loquara.mobile.toggleRequested")
}
