import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    private var isDictating: Bool { state.phase != .idle }
    private var isOnboarded: Bool { app.settings.value.onboarded }

    var body: some View {
        // Dictation can start from anywhere, even before the introduction is over.
        ZStack {
            if isOnboarded || isDictating { screens }
            if !isOnboarded { OnboardingView().opacity(isDictating ? 0 : 1).accessibilityHidden(isDictating) }
        }
        .foregroundStyle(Theme.text)
        .tint(Theme.text)
        .background(Theme.background.ignoresSafeArea())
        .onChange(of: isDictating) {
            guard isDictating else { return }
            app.path = []
            app.deletedNote = nil
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private var screens: some View {
        @Bindable var app = app
        return NavigationStack(path: $app.path) {
            HomeView(state: state, levels: levels, startedFromKeyboard: startedFromKeyboard)
                .navigationDestination(for: Screen.self) { screen in
                    switch screen {
                    case .note(let id): NoteView(id: id)
                    case .settings: SettingsView()
                    case .languages: LanguagesView()
                    case .vocabulary: VocabularyView()
                    case .anywhere: AnywhereView()
                    case .kernelCheck: KernelCheckView()
                    }
                }
        }
    }

    #if DEBUG
        private var state: DictationState { Demo.shared?.state ?? app.dictation.state }
        private var levels: [Float] { Demo.shared?.levels ?? app.dictation.levels }
        private var startedFromKeyboard: Bool {
            Demo.shared?.isReturning ?? app.recording.startedFromKeyboard
        }
    #else
        private var state: DictationState { app.dictation.state }
        private var levels: [Float] { app.dictation.levels }
        private var startedFromKeyboard: Bool { app.recording.startedFromKeyboard }
    #endif
}
