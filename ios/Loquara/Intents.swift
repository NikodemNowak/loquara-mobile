import AppIntents
import Foundation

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
