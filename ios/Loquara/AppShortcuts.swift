import AppIntents

@available(iOS 18, *)
struct LoquaraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleDictationIntent(),
            // Translated by AppShortcuts.strings, which needs the English phrase as its key.
            phrases: ["Dictate in \(.applicationName)"],
            shortTitle: "record_start",
            systemImageName: "mic.fill"
        )
    }
}
