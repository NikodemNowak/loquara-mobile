import SwiftUI

/// How far the user has come with the keyboard.
struct KeyboardSetup: Equatable {
    private(set) var isOn = Self.findKeyboard()
    /// Only what the keyboard saw when it was last used: iOS does not tell when access is taken away.
    private(set) var hadAccess = KeyboardAccess.wasSeen
    /// What the user wrote to try it.
    var trial = ""

    var isReady: Bool { isOn && hadAccess }
    var isDone: Bool { isReady && !trial.isEmpty }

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

/// Shows only what comes next: the switches in Settings, the one for full access, or a field to try the keyboard in.
struct KeyboardGuide: View {
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var isTrying: Bool
    @Binding var setup: KeyboardSetup
    /// Calls up the keyboard without a tap.
    var focuses = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if setup.isOn {
                if !setup.hadAccess { access }
                // Stays the same when access is found, as the keyboard is up by then.
                trial
            } else {
                switches
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: scenePhase) {
            setup.look()
            // The user may be back before iOS has written it down.
            try? await Task.sleep(for: .seconds(1))
            setup.look()
        }
        // The keyboard tells when it comes up, which is when it finds out that it has full access.
        .onReceive(NotificationCenter.default.publisher(for: DarwinNotification.keyboardAppeared.name)) { _ in
            setup.look()
        }
        .animation(.smooth(duration: 0.3), value: setup)
    }

    /// What the user will see in Settings, in the order of the taps.
    private var switches: some View {
        VStack(spacing: 0) {
            row(1, localized("onboarding_ios_row_keyboards")) {
                Glyph(.page, size: 18).foregroundStyle(Theme.secondaryText)
            }
            Theme.line.frame(height: 1).padding(.leading, 52)
            row(2, localized("keyboard_name")) { SwitchPicture() }
            Theme.line.frame(height: 1).padding(.leading, 52)
            row(3, localized("onboarding_ios_row_access")) { SwitchPicture() }
        }
        .background(Theme.fill.opacity(0.5), in: .rect(cornerRadius: 24, style: .continuous))
    }

    /// Only the keyboard itself knows whether it has access, and it has to appear once to tell.
    private var access: some View {
        VStack(spacing: 0) {
            row(nil, localized("keyboard_name")) { EmptyView() }
            Theme.line.frame(height: 1).padding(.leading, 52)
            row(2, localized("onboarding_ios_row_access")) { SwitchPicture() }
        }
        .background(Theme.fill.opacity(0.5), in: .rect(cornerRadius: 24, style: .continuous))
    }

    /// What is done has a check mark instead of its number.
    private func row(_ number: Int?, _ title: String, @ViewBuilder picture: () -> some View) -> some View {
        HStack(spacing: 14) {
            Group {
                if let number { Text(String(number)) } else { Glyph(.done, size: 16) }
            }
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
        TextField(localized("anywhere_keyboard_try_field"), text: $setup.trial, axis: .vertical)
            .font(Theme.bodyFont)
            .focused($isTrying)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.line) }
            // The text is much smaller than the frame around it.
            .contentShape(.rect)
            .onTapGesture { isTrying = true }
            // The keyboard would hide what is still to do.
            .onAppear { isTrying = focuses && setup.hadAccess }
        if setup.isDone {
            HStack(spacing: 10) {
                Glyph(.done)
                Text(localized("onboarding_ios_keyboard_done"))
            }
            .font(Theme.labelFont)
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
