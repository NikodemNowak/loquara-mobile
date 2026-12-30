import SwiftUI

struct OnboardingView: View {
    private enum Step {
        case welcome, languages, microphone, anywhere
    }

    @Environment(AppModel.self) private var app
    @State private var step = Step.welcome
    @State private var selected: [String] = []

    var body: some View {
        switch step {
        case .welcome: welcome
        case .languages: languages
        case .microphone: microphone
        case .anywhere: anywhere
        }
    }

    private var welcome: some View {
        page(title: "onboarding_title", body: "onboarding_body") {
            Button(localized("common_continue")) {
                // Languages kept from an older version come first.
                let kept = app.settings.value.languages
                selected = kept + app.packs.catalogue.suggested().filter { !kept.contains($0) }
                step = .languages
            }
        }
    }

    private var languages: some View {
        NavigationStack {
            LanguageList(first: selected) { language in
                LanguageChoice(language: language, selected: $selected)
            }
            .safeAreaInset(edge: .top) {
                Text(localized("onboarding_languages_body"))
                    .font(Theme.captionFont)
                    .padding(.horizontal)
            }
            .navigationTitle(localized("onboarding_languages_title"))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                buttonBar {
                    Button(downloadTitle, action: download).disabled(selected.isEmpty)
                }
            }
        }
    }

    private var microphone: some View {
        page(title: "onboarding_microphone_title", body: "onboarding_microphone_body") {
            Button(localized("onboarding_microphone_button")) {
                Task {
                    _ = await app.recording.requestMicrophone()
                    step = .anywhere
                }
            }
        }
    }

    private var anywhere: some View {
        NavigationStack {
            AnywhereView()
                .safeAreaInset(edge: .bottom) {
                    buttonBar {
                        Button(localized("record_finish")) {
                            app.settings.update { $0.with(\.onboarded, true) }
                        }
                    }
                }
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
        step = .microphone
    }

    private func page(title: String, body: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(spacing: Theme.spacing) {
            Text(localized(title))
                .font(Theme.titleFont)
                .accessibilityAddTraits(.isHeader)
            Text(localized(body)).font(Theme.bodyFont)
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) { buttonBar(buttons) }
    }

    private func buttonBar(@ViewBuilder _ buttons: () -> some View) -> some View {
        VStack(spacing: Theme.spacing, content: buttons)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding()
            .frame(maxWidth: .infinity)
            .background(.bar)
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
            HStack {
                LanguageName(language: language)
                Spacer()
                if isSelected { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
