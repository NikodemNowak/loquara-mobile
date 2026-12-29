import AppIntents
import Foundation

/// Action Button / Control Center / Lock Screen / Shortcuts intent.
///
/// `openAppWhenRun = true` ensures iOS transitions into an eligible audio
/// activation context before `AVAudioSession.setActive(true)` is called —
/// fixing the `com.apple.coreaudio.avfaudio` error that iOS throws when a
/// plain background AppIntent tries to start microphone recording cold.
public struct ToggleDictationIntent: AppIntent {
    public static var title: LocalizedStringResource = "Loquara: Dyktowanie"
    public static var description = IntentDescription("Start or stop offline TinyASR voice dictation.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        RecordingController.shared.handleDeepLink(fromKeyboard: true)
        return .result()
    }
}

public struct LoquaraShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleDictationIntent(),
            phrases: [
                "Dyktuj w \(.applicationName)",
                "Start dictation in \(.applicationName)"
            ],
            shortTitle: "Dyktuj",
            systemImageName: "mic.fill"
        )
    }
}
