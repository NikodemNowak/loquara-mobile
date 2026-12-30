import SwiftUI

/// How to dictate without opening the app first.
struct AnywhereView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var isKeyboardOn = Self.findKeyboard()

    var body: some View {
        List {
            Section {
                LabeledContent(
                    localized("anywhere_keyboard"),
                    value: localized(isKeyboardOn ? "anywhere_on" : "anywhere_off")
                )
                Text(localized("anywhere_ios_keyboard_body"))
                Button(localized("common_open_settings")) {
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                }
            }
            Section(localized("anywhere_ios_action_button")) {
                Text(localized("anywhere_ios_action_button_body"))
            }
            if #available(iOS 18, *) {
                Section(localized("anywhere_ios_control")) {
                    Text(localized("anywhere_ios_control_body"))
                }
            }
        }
        .navigationTitle(localized("anywhere_title"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { isKeyboardOn = Self.findKeyboard() }
    }

    /// iOS has no call for this, but lists the enabled keyboards in the defaults.
    private static func findKeyboard() -> Bool {
        let keyboards = UserDefaults.standard.stringArray(forKey: "AppleKeyboards") ?? []
        return keyboards.contains { $0.hasPrefix(Bundle.main.bundleIdentifier ?? "io.loquara.mobile") }
    }
}
