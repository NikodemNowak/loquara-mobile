import SwiftUI

/// How to dictate without opening the app first.
struct AnywhereView: View {
    @State private var keyboard = KeyboardSetup()

    var body: some View {
        Page(title: localized("anywhere_title")) {
            GroupTitle("anywhere_keyboard")
            if keyboard.isOn, !keyboard.hadAccess {
                Caption(localized("onboarding_ios_keyboard_access_body")).padding(.bottom, 16)
            }
            KeyboardGuide(setup: $keyboard)
            if !keyboard.isReady {
                KeyboardSettingsButton().buttonStyle(CapsuleStyle(isMain: false)).padding(.top, 16)
            }
            GroupTitle("anywhere_ios_action_button")
            ActionButtonSteps()
            if ControlSteps.areAvailable {
                GroupTitle("anywhere_ios_control")
                ControlSteps()
            }
        }
    }
}

struct ActionButtonSteps: View {
    /// For those who may not have the button.
    var namesModels = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Step(number: 1, text: localized("anywhere_ios_action_button_open"))
            Step(number: 2, text: localized("anywhere_ios_action_button_shortcut"))
            Step(number: 3, text: localized("anywhere_ios_action_button_choose"))
            if namesModels { Caption(localized("anywhere_ios_action_button_models")).padding(.top, 4) }
        }
    }
}

struct ControlSteps: View {
    static var areAvailable: Bool {
        if #available(iOS 18, *) { true } else { false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Step(number: 1, text: localized("anywhere_ios_control_open"))
            Step(number: 2, text: localized("anywhere_ios_control_add"))
            Step(number: 3, text: localized("anywhere_ios_control_choose"))
        }
    }
}

private struct Step: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(String(number))
                .font(Theme.labelFont)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 20, alignment: .leading)
            Text(text)
                .font(Theme.bodyFont)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
    }
}
