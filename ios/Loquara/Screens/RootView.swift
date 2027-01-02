import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    private var isDictating: Bool { state.phase != .idle }
    private var isForOwnField: Bool { app.recording.isForOwnField }
    private var isIntroduced: Bool { app.introduction.step == nil }
    /// The last step of the introduction shows a dictation itself, except for the keyboard.
    private var hidesIntroduction: Bool {
        isDictating && !isForOwnField && (app.introduction.step != .trial || startedFromKeyboard)
    }

    var body: some View {
        // Dictation can start from anywhere, even before the introduction is over.
        ZStack {
            if isIntroduced || hidesIntroduction { screens }
            if !isIntroduced {
                OnboardingView().opacity(hidesIntroduction ? 0 : 1).accessibilityHidden(hidesIntroduction)
            }
        }
        #if DEBUG
            // Screenshots of narrow phones.
            .frame(maxWidth: Demo.width)
        #endif
        .foregroundStyle(Theme.text)
        .tint(Theme.text)
        .background(Theme.background.ignoresSafeArea())
        .onChange(of: isDictating) {
            // The keyboard types into a field on the screen, which has to stay.
            guard isDictating, !isForOwnField else { return }
            app.path = []
            app.deletedNote = nil
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private var screens: some View {
        @Bindable var app = app
        return NavigationStack(path: $app.path) {
            HomeView(
                state: isForOwnField ? DictationState() : state,
                levels: levels,
                startedFromKeyboard: startedFromKeyboard
            )
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .note(let id): NoteView(id: id)
                case .settings: SettingsView()
                case .languages: LanguagesView()
                case .vocabulary: VocabularyView()
                case .keyboard: KeyboardPage()
                case .notes: NotesPage()
                case .privacy: PrivacyPage()
                case .about: AboutPage()
                }
            }
        }
    }

    #if DEBUG
        private var state: DictationState {
            if let demo = Demo.shared, !demo.isReal { return demo.state }
            return app.dictation.state
        }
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
