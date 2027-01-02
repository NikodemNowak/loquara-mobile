import Foundation
import Observation

/// What the keyboard shows. The app writes some of it; `refresh` reads it again.
@MainActor
@Observable
final class KeyboardModel {
    /// As many as any wave can show.
    private static let maxLevels = 300
    private static let pollInterval: Duration = .milliseconds(60)
    /// Older levels no longer show what the microphone hears.
    private static let levelPatience: Duration = .milliseconds(500)

    /// The keyboard's own dictation, or the one that runs in the app.
    var status: DictationStatus {
        let here = dictation.status
        // What is left of an older dictation here must not hide a running one there.
        let isOverHere = here.phase == .idle && appStatus.phase != .idle
        return isOverHere || here == DictationStatus() ? appStatus : here
    }
    /// Loudness of the running recording from 0 to 1, about 30 times a second, newest last. Empty while
    /// nothing is heard.
    var levels: [Float] { dictation.status.phase == .recording ? dictation.levels : appLevels }
    private(set) var appStatus = DictationStatus()
    private var appLevels: [Float] = []
    private(set) var hasNote = false
    /// Dictated text that does not belong to this field, so only the user can insert it.
    private(set) var hasPendingText = false
    private(set) var languages: [Language] = []
    private(set) var foreignOffer: ForeignOffer?
    private(set) var isForeignCollapsed = false
    /// The field takes a password.
    var isSecureField = false
    /// The corrected text can take the place of what was inserted.
    var canReplace = false
    var hasFullAccess = false
    var needsGlobe = true

    /// Set by the controller. The app plays while it is in front, the keyboard while it is.
    @ObservationIgnored var haptics: Haptics?
    /// The dictation was started or ended here, so its outcome is told here.
    @ObservationIgnored private var feels = false
    @ObservationIgnored private var awaitsSound = false
    @ObservationIgnored private var feltPhase = DictationPhase.idle
    @ObservationIgnored private var feltError: DictationError?

    let settings: SettingsStore
    let dictation: KeyboardDictation
    private let shared: SharedState
    private let signal: LiveSignal
    private var seenLevels: UInt32 = 0
    private var levelsAt = ContinuousClock.now
    private var watching: Task<Void, Never>?

    init(settings: SettingsStore, dictation: KeyboardDictation, shared: SharedState, signal: LiveSignal) {
        self.settings = settings
        self.dictation = dictation
        self.shared = shared
        self.signal = signal
        refresh()
    }

    func userStarts() {
        feels = true
        awaitsSound = true
        feltPhase = status.phase
        feltError = status.error
        haptics?.prepare()
    }

    func userEnds() {
        feels = true
        awaitsSound = false
        feltPhase = .transcribing
        feltError = status.error
        haptics?.play(.ended)
    }

    func userDiscards() {
        leaveHaptics()
        haptics?.play(.discarded)
    }

    func userRestores() {
        feels = true
        awaitsSound = false
        feltPhase = .transcribing
        haptics?.play(.restored)
    }

    /// The keyboard leaves the screen, and whatever comes next is not felt here.
    func leaveHaptics() {
        feels = false
        awaitsSound = false
    }

    /// Call when the status or the loudness changed.
    func followHaptics() {
        guard feels else { return }
        let status = status
        defer {
            feltPhase = status.phase
            feltError = status.error
        }
        if let error = status.error, error != feltError {
            leaveHaptics()
            haptics?.play(.failed)
        } else if status.phase == .recording {
            guard awaitsSound, !levels.isEmpty else { return }
            awaitsSound = false
            haptics?.play(.listening)
        } else if status.phase == .transcribing {
            // It ended by itself.
            if feltPhase == .recording { haptics?.play(.ended) }
        } else if feltPhase == .transcribing {
            leaveHaptics()
            haptics?.play(.written)
        }
    }

    func refresh() {
        readStatus()
        // Without word from the app the note may still be in the clipboard.
        hasNote = shared.lastNote != nil || (hasFullAccess && shared.languages.isEmpty)
        hasPendingText = shared.pending.isWaiting()
        languages = shared.languages
        settings.reload()
    }

    /// The cross: no to the question, or done with the result.
    func closeForeignOffer() {
        finishForeignOffer(foreignOffer?.step == .asking ? .decline : .end)
    }

    /// The next dictation, or the corrected text in place: gone without counting as a no.
    func finishForeignOffer(_ choice: ForeignAnswer.Choice = .end) {
        guard let offer = foreignOffer else { return }
        foreignOffer = nil
        isForeignCollapsed = false
        dictation.clearForeignOffer(deleteFile: true, declineCode: choice == .decline ? offer.code : nil)
        if shared.foreignOffer?.recordingID == offer.recordingID {
            shared.foreignOffer = nil
            shared.foreignAnswer = ForeignAnswer(recordingID: offer.recordingID, code: offer.code, choice: choice)
        }
    }

    /// Typing only makes it small.
    func collapseForeignOffer() {
        if foreignOffer != nil { isForeignCollapsed = true }
    }

    func expandForeignOffer() {
        isForeignCollapsed = false
    }

    func prepareAcceptForeignOffer() -> ForeignOffer? {
        guard let offer = foreignOffer else { return nil }
        // Keep the recording file on disk so the app can read it right after opening.
        dictation.clearForeignOffer(deleteFile: false)
        shared.foreignAnswer = ForeignAnswer(recordingID: offer.recordingID, code: offer.code, choice: .accept)
        foreignOffer = nil
        return offer
    }

    /// Follows a dictation in the app while the keyboard is on the screen.
    func watch() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                follow()
                let isRecording = appStatus.phase == .recording
                try? await Task.sleep(for: isRecording ? Self.pollInterval : .milliseconds(500))
            }
        }
    }

    func stopWatching() {
        watching?.cancel()
        watching = nil
        appLevels = []
    }

    private func follow() {
        // Also notices when the app is gone, which it cannot announce.
        if appStatus != DictationStatus() || signal.isAlive { readStatus() }
        guard isAppHearing else { return }
        let new = signal.levels(after: &seenLevels)
        if !new.isEmpty {
            appLevels = (appLevels + new).suffix(Self.maxLevels)
            levelsAt = .now
        } else if !appLevels.isEmpty, ContinuousClock.now - levelsAt > Self.levelPatience {
            appLevels = []
        }
    }

    private var isAppHearing: Bool {
        appStatus.phase == .recording && !appStatus.isPaused && dictation.status.phase == .idle
    }

    private func readStatus() {
        var status = shared.status.ifAlive(signal.isAlive)
        // The app may be suspended and not know it yet.
        if let id = status.id, let discardedAt = shared.orders.discardedAt(id) {
            status = status.discarded(until: discardedAt + Discarding.timeToRestore)
        }
        if let end = status.restorableUntil, end <= .now { status = DictationStatus() }
        var offer = shared.foreignOffer.flatMap { offer in
            offer.surface == .keyboard || (offer.fromKeyboard && offer.step == .done) ? offer : nil
        }
        // Nothing older than a day, and nothing the user has deleted since.
        if let found = offer,
            shared.isDeleted(spokenUntil: found.createdAt) || -found.createdAt.timeIntervalSinceNow > 86_400
        {
            shared.foreignOffer = nil
            offer = nil
        }
        if status.phase != .idle || status.restorableUntil != nil { offer = nil }
        // A new question or result is shown whole.
        if offer?.recordingID != foreignOffer?.recordingID || offer?.step != foreignOffer?.step {
            isForeignCollapsed = false
        }
        if offer != foreignOffer { foreignOffer = offer }
        guard status != appStatus else { return }
        let wasHearing = isAppHearing
        appStatus = status
        if isAppHearing != wasHearing {
            appLevels = []
            seenLevels = signal.levelCount
        }
    }

    /// Nil while there is nothing to switch between.
    var languageName: String? {
        guard settings.value.languages.count > 1 else { return nil }
        guard let code = settings.value.language else { return localized("languages_auto_short") }
        return languages.first { $0.code == code }?.shortName ?? code.uppercased()
    }

    /// The same for VoiceOver.
    var languageDescription: String {
        languages.first { $0.code == settings.value.language }?.displayName() ?? localized("languages_auto")
    }

    var message: String {
        if !hasFullAccess { return localized("keyboard_ios_full_access") }
        switch status.phase {
        case .idle: return status.error?.message ?? (status.isStandingBy ? localized("standby_ios_active") : "")
        case .recording:
            if status.isPaused { return localized("record_waiting") }
            return status.advice?.message ?? localized("record_listening")
        case .transcribing: return localized("record_transcribing")
        }
    }

    func switchLanguage() {
        haptics?.play(.step)
        settings.update { $0.withNextLanguage() }
        DarwinNotification.settingsChanged.post()
        dictation.followLanguages()
    }
}
