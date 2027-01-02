import SwiftUI

struct SettingsView: View {
    private static let groupGap: CGFloat = 22

    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var keyboard = KeyboardSetup()

    var body: some View {
        Page(title: localized("settings_title")) {
            link(.languages, "languages", localized("languages_title"), value: languages)
            link(.vocabulary, "vocabulary", localized("vocabulary_title"), value: words)
            ChoiceRow(
                icon: "microphone",
                title: localized("microphone_title"),
                note: localized("microphone_body"),
                choices: MicrophoneChoice.allCases,
                name: \.title,
                chosen: app.binding(\.microphone)
            )
            SwitchRow(
                title: localized("settings_haptics"),
                detail: localized("settings_haptics_body"),
                isOn: vibrates
            )
            .padding(.leading, 28 + Theme.spacing)
            link(
                .keyboard,
                "keyboard",
                localized("settings_keyboard"),
                detail: lacksAccess ? localized("onboarding_ios_keyboard_access_title") : nil,
                value: localized(keyboard.isOn ? "anywhere_on" : "anywhere_off")
            )
            gap
            SwitchRow(
                icon: "copy",
                title: localized("settings_copy"),
                detail: localized("settings_copy_body"),
                isOn: app.binding(\.copyNotes)
            )
            // iOS keeps the language of an app in its own settings.
            Button {
                openURL(URL(string: UIApplication.openSettingsURLString)!)
            } label: {
                Row(icon: "app", title: localized("settings_app_language"), sign: .page) { Text(appLanguage) }
            }
            gap
            link(.notes, "notes", localized("notes_title"), detail: localized("settings_notes_body"))
            link(.privacy, "privacy", localized("settings_privacy"))
            link(.about, "about", localized("settings_about"), value: AboutPage.version)
        }
        .buttonStyle(PressedStyle())
        // Perhaps the user comes back from the settings of iOS.
        .onChange(of: scenePhase) { keyboard.look() }
        .onAppear { keyboard.look() }
    }

    /// Turning it on shows what it feels like.
    private var vibrates: Binding<Bool> {
        Binding(
            get: { app.settings.value.haptics },
            set: { isOn in
                app.settings.update { $0.with(\.haptics, isOn) }
                if isOn { app.haptics.play(.listening) }
            }
        )
    }

    private var gap: some View { Color.clear.frame(height: Self.groupGap) }

    private var lacksAccess: Bool { keyboard.isOn && !keyboard.hadAccess }

    private func link(
        _ screen: Screen,
        _ icon: String,
        _ title: String,
        detail: String? = nil,
        value: String = ""
    ) -> some View {
        NavigationLink(value: screen) {
            Row(icon: icon, title: title, detail: detail, sign: .page) {
                if !value.isEmpty { Text(value).lineLimit(2) }
            }
        }
    }

    private var words: String { String(app.settings.value.vocabulary.count) }

    private var languages: String {
        let chosen = app.settings.value.languages.compactMap { app.packs.catalogue.language($0) }
        let names = chosen.enumerated().map { $0 == 0 ? $1.displayName() : $1.sentenceName() }
        return names.joined(separator: ", ")
    }

    private var appLanguage: String {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        return Language(code: code, tag: code, pack: "").nativeName
    }
}

extension AppModel {
    func binding<Value>(_ property: WritableKeyPath<Settings, Value>) -> Binding<Value> {
        Binding(
            get: { self.settings.value[keyPath: property] },
            set: { value in self.settings.update { $0.with(property, value) } }
        )
    }
}
