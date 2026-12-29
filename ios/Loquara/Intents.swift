import AppIntents
import Foundation

/// Action Button / Control Center / Lock Screen / Shortcuts intent.
/// Toggles background recording paired with a Live Activity (Dynamic Island)
/// so iOS keeps the microphone alive without forcing a jarring full-screen jump.
public struct ToggleDictationIntent: AppIntent {
    public static var title: LocalizedStringResource = "Loquara: Dyktowanie"
    public static var description = IntentDescription("Start or stop offline TinyASR voice dictation.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        RecordingController.shared.toggle()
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
