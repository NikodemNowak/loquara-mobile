@preconcurrency import ActivityKit
import Foundation

/// Shows the dictation on the Lock Screen and in the Dynamic Island.
@MainActor
final class LiveActivity {
    private static let secondsToRead: TimeInterval = 3
    private static let secondsToNotice: TimeInterval = 60 * 60
    private static let previewLength = 80
    private static let foreignPreviewLength = 120
    /// If iOS kills or suspends the app mid-download, switch from the progress bar to the resume prompt.
    private static let downloadStaleSeconds: TimeInterval = 25

    private var current: Activity<DictationActivity>?
    /// Shows a corrected text for a moment and takes no more updates.
    private var correction: Activity<DictationActivity>?
    private var startedAt = Date.now
    private var voice = VoiceWatch()
    private var lastOfferPercent = -1
    private var lastOfferStage: DictationActivity.Stage?
    private var lastOfferUpdateAt = Date.distantPast

    var hasCurrent: Bool { current != nil }

    init() {
        // If iOS killed the app while it was recording, its activity would stay there.
        for stale in Activity<DictationActivity>.activities {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Reuses the activity of a standby, as iOS allows no new one in the background. False when the user
    /// turned Live Activities off.
    @discardableResult
    func start() async -> Bool {
        startedAt = .now
        voice = VoiceWatch()
        let content = content(.recording)
        if let current, current.activityState == .active {
            await current.update(content)
            return true
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        current = try? Activity.request(attributes: DictationActivity(startedAt: startedAt), content: content)
        return current != nil
    }

    /// Call for every new sound. The system would drop updates that come too often.
    func showVoice(_ levels: [Float]) {
        guard let current, voice.hasChanged(levels, now: .now) else { return }
        var state = current.content.state
        guard state.stage == .recording, !state.isPaused else { return }
        state.isHeard = voice.isHeard
        Task {
            // It may have ended meanwhile.
            guard current.content.state.stage == .recording else { return }
            await current.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    func showPaused(_ isPaused: Bool) async {
        await current?.update(content(.recording, isPaused: isPaused))
    }

    /// Opens the Dynamic Island for a moment, so that one tap is enough to discard what nobody meant to start.
    func open() async {
        guard let current else { return }
        // iOS opens it only for an alert, and an alert without a sound of its own would be recorded.
        let alert = AlertConfiguration(title: "record_listening", body: "Loquara", sound: .named("silence.wav"))
        await current.update(current.content, alertConfiguration: alert)
    }

    /// With the way back.
    func showDiscarded() async {
        await current?.update(content(.discarded, localized("record_discarded")))
    }

    func showTranscribing() async {
        await current?.update(content(.transcribing))
    }

    /// Shows the outcome for a moment, then only that the microphone stays open. Anyone may see the Lock
    /// Screen, so the text must not stay there.
    func showStandby(until end: Date, after state: DictationState) async {
        guard let current else { return }
        await current.update(outcome(state, standsByUntil: end))
        Task {
            try? await Task.sleep(for: .seconds(Self.secondsToRead))
            // Another dictation may have begun meanwhile.
            var shown = current.content.state
            guard shown.stage == .done, shown.standsByUntil == end else { return }
            shown.text = ""
            await current.update(ActivityContent(state: shown, staleDate: nil))
        }
    }

    /// Shows the outcome briefly without ending the activity, while checking for a foreign language.
    func showOutcomePendingOffer(_ state: DictationState) async {
        await current?.update(outcome(state))
    }

    /// Shows the foreign-language question, download progress, resume prompt, or corrected text.
    func showForeignOffer(_ offer: ForeignOffer) async {
        guard let current else { return }
        let now = Date.now
        let mapped = offerContent(offer, now: now)
        let stageChanged = mapped.state.stage != lastOfferStage
        if mapped.state.stage == .foreignDownloading, !stageChanged {
            let delta = abs(offer.percent - lastOfferPercent)
            if delta < 5, now.timeIntervalSince(lastOfferUpdateAt) < 1, offer.percent < 100 { return }
        }
        lastOfferStage = mapped.state.stage
        lastOfferPercent = offer.percent
        lastOfferUpdateAt = now
        let alert =
            stageChanged && mapped.state.stage == .foreignAsk
            ? AlertConfiguration(
                title: LocalizedStringResource(stringLiteral: offer.title),
                body: "Loquara",
                sound: .named("silence.wav")
            )
            : nil
        await current.update(mapped, alertConfiguration: alert)
        // Anyone may see the Lock Screen, so the words stay there no longer than those of any dictation.
        if offer.step == .done {
            self.current = nil
            correction = current
            lastOfferStage = nil
            await current.end(mapped, dismissalPolicy: .after(.now + Self.secondsToRead))
        }
    }

    /// The corrected text was copied from it, so it has nothing more to offer.
    func dismissCorrection() async {
        await correction?.end(nil, dismissalPolicy: .immediate)
        correction = nil
    }

    func offerContent(
        _ offer: ForeignOffer,
        now: Date
    ) -> ActivityContent<DictationActivity.ContentState> {
        var state = DictationActivity.ContentState(stage: .foreignAsk, startedAt: startedAt)
        state.text = offer.title
        state.detail = offer.detail ?? ""
        state.code = offer.code
        state.progress = Double(offer.percent) / 100
        state.isCopied = offer.isCopied
        var staleDate: Date?
        switch offer.step {
        case .asking:
            state.stage = .foreignAsk
        case .downloading where offer.needsResume:
            state.stage = .foreignResume
            state.text = localized("foreign_resume")
            state.detail = ""
        case .downloading:
            state.stage = .foreignDownloading
            staleDate = now + Self.downloadStaleSeconds
        case .offline:
            state.stage = .foreignOffline
        case .reading:
            state.stage = .foreignReading
            staleDate = now + 45
        case .done:
            state.stage = .foreignDone
            state.text = String(offer.text.prefix(Self.foreignPreviewLength))
        case .failed:
            state.stage = .foreignFailed
        }
        return ActivityContent(state: state, staleDate: staleDate)
    }

    func discard() {
        guard let ended = current else { return }
        current = nil
        lastOfferStage = nil
        lastOfferPercent = -1
        Task { await ended.end(nil, dismissalPolicy: .immediate) }
    }

    /// Shows the outcome for a moment, but for longer if the dictation ended by itself: nobody may be looking.
    func finish(_ state: DictationState) async {
        guard let ended = current else { return }
        current = nil
        lastOfferStage = nil
        lastOfferPercent = -1
        let seconds = state.ending == nil ? Self.secondsToRead : Self.secondsToNotice
        await ended.end(outcome(state), dismissalPolicy: .after(.now + seconds))
    }

    /// Its note was deleted.
    func forgetOutcome() async {
        for shown in Activity<DictationActivity>.activities where shown.id != current?.id {
            await shown.end(nil, dismissalPolicy: .immediate)
        }
        guard let current, current.content.state.stage == .done else { return }
        var state = current.content.state
        state.text = ""
        await current.update(ActivityContent(state: state, staleDate: nil))
    }

    private func outcome(
        _ state: DictationState,
        standsByUntil: Date? = nil
    ) -> ActivityContent<DictationActivity.ContentState> {
        if let error = state.error { return content(.failed, error.message, standsByUntil: standsByUntil) }
        if let ending = state.ending { return content(.done, ending.message, standsByUntil: standsByUntil) }
        let preview = String((state.lastNote?.text ?? "").prefix(Self.previewLength))
        return content(.done, preview, isCopied: state.isCopied, standsByUntil: standsByUntil)
    }

    private func content(
        _ stage: DictationActivity.Stage,
        _ text: String = "",
        isPaused: Bool = false,
        isCopied: Bool = false,
        standsByUntil: Date? = nil
    ) -> ActivityContent<DictationActivity.ContentState> {
        let state = DictationActivity.ContentState(
            stage: stage,
            text: text,
            startedAt: startedAt,
            isPaused: isPaused,
            isCopied: isCopied,
            standsByUntil: standsByUntil
        )
        return ActivityContent(state: state, staleDate: nil)
    }
}
