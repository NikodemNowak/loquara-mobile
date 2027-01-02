import SwiftUI

/// Leads through everything that matters. The languages download meanwhile.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app
    @State private var keyboardSetup = KeyboardSetup()
    @State private var selected: [String] = []
    /// They stay on top of the list even when they are taken out, so that no row jumps away from the finger.
    @State private var suggested: [String] = []
    @State private var query = ""

    private var step: Introduction.Step { app.introduction.step ?? .welcome }

    var body: some View {
        VStack(spacing: 0) {
            OnboardingBar(step: step, onBack: back)
            Group {
                switch step {
                case .welcome: welcome
                case .languages: languages
                case .microphone: microphone
                case .keyboard: keyboard
                case .button: button
                case .trial: TrialView()
                }
            }
            .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.25), value: step)
        .onChange(of: step) { AccessibilityNotification.ScreenChanged().post() }
    }

    private func next() { app.introduction.next() }

    private func back() {
        // What was said in the trial is not wanted any more.
        if app.dictation.state.phase == .recording || app.recording.isStarting { app.recording.discard() }
        app.introduction.back()
    }

    private var welcome: some View {
        OnboardingPage(title: localized("onboarding_title"), text: localized("onboarding_body"), hasMark: true) {
            EmptyView()
        } button: {
            Button(localized("common_continue"), action: next)
        }
    }

    // MARK: - Languages

    private var languages: some View {
        OnboardingPage(
            title: localized("onboarding_languages_title"),
            text: localized("onboarding_languages_body")
        ) {
            SearchPill(prompt: "languages_search", query: $query).padding(.bottom, 12)
            if app.packs.catalogue.languages(matching: query).isEmpty {
                Caption(localized("languages_nothing_found"))
            }
            LazyVStack(spacing: 0) {
                ForEach(app.packs.catalogue.languages(matching: query, first: suggested)) {
                    LanguageChoice(language: $0, selected: $selected)
                }
            }
        } button: {
            VStack(spacing: 4) {
                Button(downloadTitle, action: download).disabled(selected.isEmpty)
                if downloadBytes > 0 { QuietButton("onboarding_later", action: next) }
            }
        }
        .onAppear(perform: suggest)
    }

    private func suggest() {
        guard suggested.isEmpty else { return }
        // Languages kept from an older version come first.
        let kept = app.settings.value.languages
        suggested = kept + app.packs.catalogue.suggested().filter { !kept.contains($0) }
        // Whoever has chosen already does not want the others.
        selected = app.introduction.allowsDownloads && !kept.isEmpty ? kept : suggested
    }

    private var downloadBytes: Int64 {
        app.packs.catalogue.downloadBytes(for: selected, installed: app.packs.installed ?? [])
    }

    private var downloadTitle: String {
        downloadBytes > 0
            ? localized("onboarding_download", downloadBytes.formattedSize) : localized("common_continue")
    }

    private func download() {
        for code in app.settings.value.languages where !selected.contains(code) {
            app.packs.remove(code)
        }
        app.introduction.onLanguagesChosen()
        app.download(selected)
        next()
    }

    // MARK: - Microphone

    private var microphone: some View {
        OnboardingPage(
            title: localized("onboarding_microphone_title"),
            text: localized("onboarding_microphone_body")
        ) {
            EmptyView()
        } button: {
            Button(localized("common_continue")) {
                Task {
                    // Whoever refuses goes on too, and the trial tells how to change it.
                    await app.recording.requestMicrophone()
                    if step == .microphone { next() }
                }
            }
        }
    }

    // MARK: - Keyboard

    private var keyboard: some View {
        OnboardingPage(title: localized(keyboardTitle), text: localized(keyboardText)) {
            KeyboardGuide(setup: $keyboardSetup, focuses: true)
            if keyboardSetup.isReady, Self.offeredMinutes.contains(app.settings.value.standbyMinutes) {
                SwitchRow(
                    title: localized("onboarding_ios_standby_title"),
                    detail: localized("onboarding_ios_standby_body"),
                    isOn: standsBy
                )
                .padding(.top, 20)
            }
        } button: {
            if keyboardSetup.isReady {
                Button(localized("common_continue"), action: next)
            } else {
                VStack(spacing: 4) {
                    KeyboardSettingsButton()
                    QuietButton("onboarding_later", action: next)
                }
            }
        }
    }

    private var keyboardTitle: String {
        guard keyboardSetup.isOn else { return "onboarding_keyboard_title" }
        return keyboardSetup.hadAccess ? "onboarding_ios_keyboard_try_title" : "onboarding_ios_keyboard_access_title"
    }

    private var keyboardText: String {
        guard keyboardSetup.isOn else { return "onboarding_ios_keyboard_body" }
        guard keyboardSetup.hadAccess else { return "onboarding_ios_keyboard_access_body" }
        let isReady = app.settings.value.activeLanguages.contains { app.packs.isReady($0) }
        return isReady ? "onboarding_ios_keyboard_try_body" : "onboarding_ios_keyboard_wait_body"
    }

    /// Whoever chose another time in the settings is not asked.
    private static let offeredMinutes = [0, 5]

    private var standsBy: Binding<Bool> {
        Binding(
            get: { app.settings.value.standbyMinutes > 0 },
            set: { isOn in app.settings.update { $0.with(\.standbyMinutes, isOn ? 5 : 0) } }
        )
    }

    // MARK: - Button

    /// Only what this phone has. The settings show everything.
    private var button: some View {
        OnboardingPage(
            title: localized("onboarding_ios_button_title"),
            text: localized(ActionButton.isThere ? "onboarding_ios_button_body" : "onboarding_ios_control_body")
        ) {
            if ActionButton.isThere { ActionButtonSteps(namesModels: false) } else { ControlSteps() }
        } button: {
            Button(localized("common_continue"), action: next)
        }
    }
}

/// The way back, and how far the download is. Always as tall, so that nothing below it moves.
private struct OnboardingBar: View {
    @Environment(AppModel.self) private var app
    let step: Introduction.Step
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: Theme.spacing) {
            if step != .welcome {
                Button(action: onBack) {
                    Glyph(.back, size: 22)
                        .frame(width: Theme.minimumTarget, height: Theme.minimumTarget, alignment: .leading)
                }
                .buttonStyle(PressedStyle())
                .accessibilityLabel(localized("common_back"))
            }
            Spacer(minLength: 0)
            // The trial shows more of it.
            if step != .trial, let download { status(download) }
        }
        .padding(.horizontal, Theme.margin)
        .frame(height: 52)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .frame(maxWidth: Theme.readableWidth)
    }

    private var download: Download? { app.packs.firstDownload(of: app.settings.value.languages) }

    private func status(_ download: Download) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(text(download))
                .font(Theme.captionFont)
                .monospacedDigit()
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if case .running = download {
                Theme.line
                    .overlay(alignment: .leading) {
                        Theme.text.scaleEffect(x: download.fraction, anchor: .leading)
                    }
                    .frame(width: 120, height: 1.5)
                    .animation(.linear(duration: 0.3), value: download.fraction)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func text(_ download: Download) -> String {
        switch download {
        case .waiting: localized("languages_waiting")
        case .running: localized("languages_downloading", String(Int(download.fraction * 100)))
        case .failed(let failure): failure.message
        }
    }
}

/// One step: a thought, what belongs to it, and what to do at the bottom.
struct OnboardingPage<Content: View, Main: View>: View {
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
                Text(title)
                    .font(Theme.titleFont)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 12)
                Text(text)
                    .font(Theme.bodyFont)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.bottom, 24)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.margin)
            .padding(.top, 12)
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

/// Below the main button.
struct QuietButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(localized(title))
                .font(Theme.labelFont)
                .frame(minWidth: 120, minHeight: Theme.minimumTarget)
        }
        .buttonStyle(PressedStyle())
    }
}

private struct LanguageChoice: View {
    @Environment(AppModel.self) private var app
    let language: Language
    @Binding var selected: [String]

    private var isSelected: Bool { selected.contains(language.code) }

    var body: some View {
        Button {
            app.haptics.play(.step)
            if isSelected {
                selected.removeAll { $0 == language.code }
            } else {
                selected.append(language.code)
            }
        } label: {
            LanguageRow(language: language) {
                Glyph(.circle, size: 26)
                    .foregroundStyle(isSelected ? .clear : Theme.line)
                    .background { if isSelected { Circle().fill(Theme.text).padding(2) } }
                    .overlay { if isSelected { Glyph(.done, size: 16).foregroundStyle(Theme.background) } }
            }
        }
        .buttonStyle(PressedStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
