import SwiftUI

/// How to dictate without opening the app first.
struct AnywhereView: View {
    var body: some View {
        Page(title: localized("anywhere_title")) {
            GroupTitle("anywhere_keyboard")
            KeyboardSteps()
            GroupTitle("anywhere_ios_action_button")
            ActionButtonSteps()
            if #available(iOS 18, *) {
                GroupTitle("anywhere_ios_control")
                ControlSteps()
            }
        }
    }
}

/// Turning on the keyboard, with what is already done checked off.
struct KeyboardSteps: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOn = Self.findKeyboard()
    /// Only what the keyboard saw when it was last used: iOS does not tell when access is taken away.
    @State private var hadAccess = KeyboardAccess.wasSeen
    @State private var trial = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Step(number: 1, text: localized("anywhere_ios_keyboard_open"), isDone: isOn) {
                Button(localized("common_open_settings")) {
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                }
                .buttonStyle(CapsuleStyle(isMain: false))
            }
            Step(number: 2, text: localized("anywhere_ios_keyboard_turn_on"), isDone: isOn)
            Step(number: 3, text: localized("anywhere_ios_keyboard_access")) {
                if isOn && hadAccess { Caption(localized("anywhere_ios_keyboard_access_seen")) }
            }
            Step(number: 4, text: localized("anywhere_ios_keyboard_try"), isDone: isOn && hadAccess) {
                if isOn {
                    TextField(localized("anywhere_ios_keyboard_try_field"), text: $trial, axis: .vertical)
                        .font(Theme.bodyFont)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .overlay { RoundedRectangle(cornerRadius: 22).stroke(Theme.line) }
                }
            }
        }
        .onChange(of: scenePhase) { look() }
        .onChange(of: trial) { look() }
        .animation(.smooth(duration: 0.3), value: [isOn, hadAccess])
    }

    private func look() {
        isOn = Self.findKeyboard()
        hadAccess = KeyboardAccess.wasSeen
    }

    /// iOS has no call for this, but lists the enabled keyboards in the defaults.
    private static func findKeyboard() -> Bool {
        let keyboards = UserDefaults.standard.stringArray(forKey: "AppleKeyboards") ?? []
        return keyboards.contains { $0.hasPrefix(Bundle.main.bundleIdentifier ?? "io.loquara.mobile") }
    }
}

struct ActionButtonSteps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Step(number: 1, text: localized("anywhere_ios_action_button_open"))
            Step(number: 2, text: localized("anywhere_ios_action_button_shortcut"))
            Step(number: 3, text: localized("anywhere_ios_action_button_choose"))
            Caption(localized("anywhere_ios_action_button_models")).padding(.top, 4)
        }
    }
}

struct ControlSteps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Step(number: 1, text: localized("anywhere_ios_control_open"))
            Step(number: 2, text: localized("anywhere_ios_control_add"))
            Step(number: 3, text: localized("anywhere_ios_control_choose"))
        }
    }
}

private struct Step<Action: View>: View {
    let number: Int
    let text: String
    var isDone = false
    @ViewBuilder let action: Action

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Group {
                if isDone {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityLabel(localized("record_finish"))
                } else {
                    Text(String(number)).font(Theme.labelFont).foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(width: 20, alignment: .leading)
            VStack(alignment: .leading, spacing: 12) {
                Text(text)
                    .font(Theme.bodyFont)
                    .lineSpacing(2)
                    .opacity(isDone ? 0.65 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                action
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
    }
}

extension Step where Action == EmptyView {
    init(number: Int, text: String, isDone: Bool = false) {
        self.init(number: number, text: text, isDone: isDone) { EmptyView() }
    }
}
