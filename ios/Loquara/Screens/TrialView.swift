import AVFAudio
import SwiftUI

/// The last step of the introduction: a real dictation, as soon as the model is there.
struct TrialView: View {
    private static let waveHeight: CGFloat = 268
    /// The wave reaches this far below the top of the buttons, where its light has faded.
    private static let waveOverlap: CGFloat = 70

    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var spoken: [String] = []
    /// Changes with every try, so that old words do not turn into new ones.
    @State private var session = 0
    /// Made before this step, perhaps with the keyboard.
    @State private var earlierNote: Int64?
    @State private var isRefused = false
    @State private var estimate = WaitEstimate()

    private var state: DictationState { app.dictation.state }
    private var languages: [String] { app.settings.value.activeLanguages }

    private var stage: Trial {
        Trial(
            state,
            isStarting: app.recording.isStarting,
            // Until the disk is checked, nobody should see that something is missing.
            isReady: app.packs.installed == nil || languages.contains { app.packs.isReady($0) },
            hasLanguage: !languages.isEmpty && app.introduction.allowsDownloads,
            isRefused: isRefused,
            earlierNote: earlierNote
        )
    }

    var body: some View {
        let stage = stage
        let isOn = stage == .speaking
        GeometryReader { area in
            ScrollViewReader { scroll in
                OnboardingPage(title: title(stage), text: text(stage)) {
                    switch stage {
                    case .waiting: progress
                    case .noLanguage, .refused: EmptyView()
                    default: words(width: min(area.size.width, Theme.readableWidth) - 2 * Theme.margin)
                    }
                    // Keeps the newest words above the wave.
                    Color.clear.frame(height: isOn ? Self.waveHeight - Self.waveOverlap : 0).id("end")
                } button: {
                    buttons(stage)
                        .background(alignment: .top) {
                            LiveWave(levels: app.dictation.levels, isOn: isOn, isPaused: state.isPaused)
                                .frame(width: area.size.width, height: Self.waveHeight)
                                .offset(y: Self.waveOverlap - Self.waveHeight)
                        }
                }
                .frame(maxWidth: .infinity)
                .onChange(of: spoken) {
                    if isOn { withAnimation(.smooth(duration: 0.4)) { scroll.scrollTo("end", anchor: .bottom) } }
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: stage)
        .onAppear(perform: begin)
        .onChange(of: scenePhase) { look() }
        .onChange(of: state) { follow() }
        .onChange(of: app.recording.isStarting) { if app.recording.isStarting { clear() } }
        .onChange(of: download, initial: true) { estimate.follow(download, at: .now) }
        .onChange(of: stage) {
            AccessibilityNotification.Announcement(title(stage) + ". " + text(stage)).post()
        }
    }

    private func title(_ stage: Trial) -> String {
        switch stage {
        case .noLanguage: localized("onboarding_no_language_title")
        case .waiting: localized(isStopped ? "onboarding_wait_stopped_title" : "onboarding_wait_title")
        case .refused: localized("onboarding_microphone_title")
        case .ready, .speaking, .writing: localized("onboarding_try_title")
        case .done: localized("onboarding_try_done_title")
        }
    }

    private func text(_ stage: Trial) -> String {
        switch stage {
        case .noLanguage: localized("onboarding_no_language_body")
        case .waiting: localized("onboarding_wait_body")
        case .refused: localized("error_microphone_denied")
        case .ready: state.error?.message ?? localized("onboarding_try_body")
        case .speaking:
            state.isPaused
                ? localized("record_ios_waiting") : state.advice?.message ?? localized("onboarding_try_body")
        case .writing: localized("record_transcribing")
        case .done: localized("onboarding_try_done_body")
        }
    }

    // MARK: - The download

    /// Brings the first language that is missing.
    private var download: Download? { app.packs.firstDownload(of: languages) }

    private var isStopped: Bool {
        if case .failed = download { true } else { false }
    }

    @ViewBuilder private var progress: some View {
        if let coming = languages.first(where: { app.packs.download(of: $0) != nil }) {
            VStack(alignment: .leading, spacing: 8) {
                DownloadStatus(code: coming)
                if let seconds = estimate.seconds {
                    let minutes = WaitEstimate.minutes(seconds)
                    Caption(
                        minutes.map { localized("onboarding_wait_minutes", String($0)) }
                            ?? localized("onboarding_wait_short")
                    )
                }
            }
        }
    }

    /// Only while some of the languages are still missing.
    private var readyLanguages: String? {
        let ready = languages.filter { app.packs.isReady($0) }
        guard app.packs.installed != nil, !ready.isEmpty, ready.count < languages.count else { return nil }
        return ready.compactMap { app.packs.catalogue.language($0)?.displayName() }.joined(separator: ", ")
    }

    // MARK: - The words

    @ViewBuilder private func words(width: CGFloat) -> some View {
        if spoken.isEmpty, stage == .ready, let readyLanguages {
            Caption(localized("onboarding_try_ready", readyLanguages))
        }
        SpectrumText(phrases: spoken, font: Theme.speechFont(typeSize), width: width)
            .id(session)
            .transition(.opacity)
    }

    private func follow() {
        guard state.phase == .idle else {
            let words = (state.phrases + [state.tentative]).filter { !$0.isEmpty }
            if !words.isEmpty { spoken = words }
            return
        }
        look()
        if let note = state.lastNote, note.id != earlierNote {
            // The words are usually there already. Without them, the whole text arrives at once.
            if TextPieces.join(spoken) != note.text { spoken = [note.text] }
        } else if !spoken.isEmpty {
            clear()
        }
    }

    private func clear() {
        session += 1
        spoken = []
    }

    // MARK: - The buttons

    private func buttons(_ stage: Trial) -> some View {
        VStack(spacing: 4) {
            switch stage {
            case .noLanguage:
                Button(localized("onboarding_no_language_choose")) { app.introduction.chooseLanguages() }
                later
            case .waiting:
                later
            case .refused:
                Button(localized("common_open_settings")) {
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                }
                later
            case .ready, .speaking, .writing:
                DictateButton(phase: stage == .speaking ? .recording : state.phase) { app.recording.toggle() }
                    .padding(.bottom, 8)
                later
            case .done:
                Button(localized("record_finish")) { app.finishIntroduction() }
                QuietButton("common_try_again") { app.recording.toggle() }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var later: some View {
        QuietButton("onboarding_later") { app.finishIntroduction() }
    }

    private func begin() {
        // Nothing from before belongs to this step.
        app.dictation.dismissError()
        earlierNote = state.lastNote?.id
        look()
        app.downloadMissing()
    }

    private func look() {
        isRefused = AVAudioApplication.shared.recordPermission == .denied
    }
}
