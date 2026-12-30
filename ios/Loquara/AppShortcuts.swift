import AppIntents

struct LoquaraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        if #available(iOS 18, *) {
            AppShortcut(
                intent: ToggleDictationIntent(),
                // Translated by AppShortcuts.strings, which needs the English phrase as its key.
                phrases: ["Dictate in \(.applicationName)"],
                shortTitle: "record_start",
                systemImageName: "mic.fill"
            )
        }
    }
}
