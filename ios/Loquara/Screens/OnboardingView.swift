import SwiftUI

struct OnboardingView: View {
    private enum Stage: String {
        case welcome, languages, microphone, keyboard, standby, button
    }

    @Environment(AppModel.self) private var app
    /// Kept, because iOS closes the app when the user changes its switches in Settings.
    @AppStorage("onboardingStage") private var stage = Stage.welcome
    @State private var keyboardSetup = KeyboardSetup()
    @State private var selected: [String] = []
    /// They stay on top of the list even when they are taken out, so that no row jumps away from the finger.
    @State private var suggested: [String] = []
    @State private var query = ""

    var body: some View {
        Group {
            switch stage {
            case .welcome: welcome
            case .languages: languages
            case .microphone: microphone
            case .keyboard: keyboard
            case .standby: standby
            case .button: button
            }
        }
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.25), value: stage)
    }

    private var welcome: some View {
        OnboardingPage(title: "onboarding_title", text: "onboarding_body", hasMark: true) {
            EmptyView()
        } button: {
            Button(localized("common_continue")) { stage = .languages }
        }
    }

    private var languages: some View {
        OnboardingPage(title: "onboarding_languages_title", text: "onboarding_languages_body") {
            SearchField(prompt: "languages_search", query: $query)
            LazyVStack(spacing: 0) {
                ForEach(app.packs.catalogue.languages(matching: query, first: suggested)) {
                    LanguageChoice(language: $0, selected: $selected)
                }
            }
        } button: {
            Button(downloadTitle, action: download).disabled(selected.isEmpty)
        }
        .onAppear {
            guard suggested.isEmpty else { return }
            // Languages kept from an older version come first.
            let kept = app.settings.value.languages
            selected = kept + app.packs.catalogue.suggested().filter { !kept.contains($0) }
            suggested = selected
        }
    }

    private var microphone: some View {
        OnboardingPage(title: "onboarding_microphone_title", text: "onboarding_microphone_body") {
            EmptyView()
        } button: {
            Button(localized("onboarding_microphone_button")) {
                Task {
                    await app.recording.requestMicrophone()
                    stage = .keyboard
                }
            }
        }
    }

    private var keyboard: some View {
        OnboardingPage(
            title: keyboardSetup.isOn ? "onboarding_ios_keyboard_try_title" : "onboarding_ios_keyboard_title",
            text: keyboardSetup.isOn ? "onboarding_ios_keyboard_try_body" : "onboarding_ios_keyboard_body"
        ) {
            KeyboardGuide(setup: $keyboardSetup, focuses: true)
        } button: {
            VStack(spacing: 4) {
                if keyboardSetup.isDone {
                    Button(localized("common_continue")) { stage = .standby }
                } else {
                    if !keyboardSetup.isOn { KeyboardSettingsButton() }
                    Button(localized("onboarding_ios_later")) { stage = .standby }
                        .buttonStyle(PressedStyle())
                        .font(Theme.labelFont)
                        .frame(minHeight: Theme.minimumTarget)
                }
            }
        }
    }

    private var standby: some View {
        OnboardingPage(title: "onboarding_ios_standby_title", text: "onboarding_ios_standby_body") {
            EmptyView()
        } button: {
            VStack(spacing: 4) {
                Button(localized("onboarding_ios_standby_yes")) { standBy(minutes: 5) }
                Button(localized("onboarding_ios_standby_no")) { standBy(minutes: 0) }
                    .buttonStyle(PressedStyle())
                    .font(Theme.labelFont)
                    .frame(minHeight: Theme.minimumTarget)
            }
        }
    }

    private func standBy(minutes: Int) {
        app.settings.update { $0.with(\.standbyMinutes, minutes) }
        stage = .button
    }

    private var button: some View {
        OnboardingPage(title: "onboarding_ios_button_title", text: "onboarding_ios_button_body") {
            GroupTitle("anywhere_ios_action_button")
            ActionButtonSteps()
            if #available(iOS 18, *) {
                GroupTitle("anywhere_ios_control")
                ControlSteps()
            }
        } button: {
            Button(localized("record_finish")) { app.settings.update { $0.with(\.onboarded, true) } }
        }
    }

    private var downloadTitle: String {
        let bytes = app.packs.catalogue.downloadBytes(for: selected, installed: app.packs.installed ?? [])
        return bytes > 0 ? localized("onboarding_download", bytes.formattedSize) : localized("common_continue")
    }

    private func download() {
        for code in app.settings.value.languages where !selected.contains(code) {
            app.packs.remove(code)
        }
        app.packs.add(selected)
        stage = .microphone
    }
}

private struct OnboardingPage<Content: View, Main: View>: View {
    let title: String
    let text: String
    var hasMark = false
    @ViewBuilder let content: Content
    @ViewBuilder let button: Main

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if hasMark {
                    Mark()
                        .fill(Theme.text)
                        .frame(width: 96, height: 96)
                        .padding(.top, 60)
                        .padding(.bottom, 32)
                        .accessibilityHidden(true)
                }
                Text(localized(title))
                    .font(Theme.titleFont)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 12)
                Text(localized(text))
                    .font(Theme.bodyFont)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.bottom, 24)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.margin)
            .padding(.top, 48)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            button
                .buttonStyle(CapsuleStyle())
                .padding(.horizontal, Theme.margin)
                .padding(.top, 36)
                .padding(.bottom, 12)
                .background(BottomFade(height: 30))
        }
        .frame(maxWidth: Theme.readableWidth)
    }
}

private struct LanguageChoice: View {
    let language: Language
    @Binding var selected: [String]

    private var isSelected: Bool { selected.contains(language.code) }

    var body: some View {
        Button {
            if isSelected {
                selected.removeAll { $0 == language.code }
            } else {
                selected.append(language.code)
            }
        } label: {
            LanguageRow(language: language) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 23, weight: .light))
                    .foregroundStyle(isSelected ? Theme.text : Theme.line)
            }
        }
        .buttonStyle(PressedStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
