import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    private var isDictating: Bool { app.dictation.state.phase != .idle }

    var body: some View {
        // An overlay and not a sheet, so that dictation can start from any screen.
        ZStack {
            Group {
                if app.settings.value.onboarded {
                    screens
                } else {
                    OnboardingView()
                }
            }
            .accessibilityHidden(isDictating)

            if isDictating { RecordingView() }
        }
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
            NotesView()
                .navigationDestination(for: Screen.self) { screen in
                    switch screen {
                    case .note(let id): NoteView(id: id)
                    case .settings: SettingsView()
                    case .languages: LanguagesView()
                    case .addLanguage: AddLanguageView()
                    case .vocabulary: VocabularyView()
                    case .anywhere: AnywhereView()
                    }
                }
        }
    }
}
