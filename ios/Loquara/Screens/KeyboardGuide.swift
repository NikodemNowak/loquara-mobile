import SwiftUI

/// How far the user has come with the keyboard.
struct KeyboardSetup: Equatable {
    private(set) var isOn = Self.findKeyboard()
    /// Only what the keyboard saw when it was last used: iOS does not tell when access is taken away.
    private(set) var hadAccess = KeyboardAccess.wasSeen
    /// What the user wrote to try it.
    var trial = ""

    var isDone: Bool { isOn && hadAccess && !trial.isEmpty }

    mutating func look() {
        isOn = Self.findKeyboard()
        hadAccess = KeyboardAccess.wasSeen
    }

    /// iOS has no call for this, but lists the enabled keyboards in the defaults.
    private static func findKeyboard() -> Bool {
        let keyboards = UserDefaults.standard.stringArray(forKey: "AppleKeyboards") ?? []
        return keyboards.contains { $0.hasPrefix(Bundle.main.bundleIdentifier ?? "io.loquara.mobile") }
    }
}

/// Shows only what comes next: the switches in Settings, or a field to try the keyboard in.
struct KeyboardGuide: View {
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var isTrying: Bool
    @Binding var setup: KeyboardSetup
    /// Calls up the keyboard without a tap.
    var focuses = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if setup.isOn { trial } else { switches }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: scenePhase) { setup.look() }
        .task {
            // The user may be back before iOS has written it down.
            while !Task.isCancelled {
                setup.look()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .animation(.smooth(duration: 0.3), value: setup)
    }

    /// What the user will see in Settings, in the order of the taps.
    private var switches: some View {
        VStack(spacing: 0) {
            row(1, localized("onboarding_ios_row_keyboards")) {
                Image(systemName: "chevron.right").foregroundStyle(Theme.secondaryText)
            }
            Theme.line.frame(height: 1).padding(.leading, 52)
            row(2, localized("keyboard_name")) { SwitchPicture() }
            Theme.line.frame(height: 1).padding(.leading, 52)
            row(3, localized("onboarding_ios_row_access")) { SwitchPicture() }
        }
        .background(Theme.fill.opacity(0.5), in: .rect(cornerRadius: 24, style: .continuous))
    }

    private func row(_ number: Int, _ title: String, @ViewBuilder picture: () -> some View) -> some View {
        HStack(spacing: 14) {
            Text(String(number))
                .font(Theme.labelFont)
                .foregroundStyle(Theme.background)
                .frame(width: 26, height: 26)
                .background(Theme.text, in: .circle)
            Text(title).font(Theme.bodyFont).frame(maxWidth: .infinity, alignment: .leading)
            picture()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 60)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var trial: some View {
        TextField(localized("anywhere_ios_keyboard_try_field"), text: $setup.trial, axis: .vertical)
            .font(Theme.bodyFont)
            .focused($isTrying)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.line) }
            .onAppear { isTrying = focuses }
        if setup.isDone {
            Label(localized("onboarding_ios_keyboard_done"), systemImage: "checkmark").font(Theme.labelFont)
        } else if !setup.hadAccess {
            Caption(localized("onboarding_ios_keyboard_access_body"))
            KeyboardSettingsButton().buttonStyle(CapsuleStyle(isMain: false))
        }
    }
}

/// iOS opens the page of the app there, where the keyboard is one tap away.
struct KeyboardSettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button(localized("common_open_settings")) {
            openURL(URL(string: UIApplication.openSettingsURLString)!)
        }
    }
}

private struct SwitchPicture: View {
    var body: some View {
        Capsule()
            .fill(Theme.text)
            .frame(width: 46, height: 28)
            .overlay(alignment: .trailing) { Circle().fill(Theme.background).padding(3) }
            .accessibilityHidden(true)
    }
}
