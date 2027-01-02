import Observation
import UIKit
import os

/// Starts and finishes dictation on behalf of the screen, the keyboard, the Live Activity and intents.
@MainActor
@Observable
final class DictationController {
    /// Waiting for the permission or the microphone.
    private(set) var isStarting = false

    /// The user should go back to the app they came from.
    private(set) var startedFromKeyboard = false

    /// The keyboard was used in this app, so the field stays on the screen and there is nowhere to go back to.
    private(set) var isForOwnField = false

    /// The microphone stays open until then, so that the keyboard can start without opening the app.
    private(set) var standsByUntil: Date? {
        didSet { dictation.isStandingBy = standsByUntil != nil }
    }

    private let dictation: Dictation
    private let packs: LanguagePacks
    private let microphone: AudioCapture
    private let settings: SettingsStore
    private let haptics: Haptics?
    private let shared: SharedState
    private let activity: LiveActivity?
    /// Whether a URL may start the microphone without a mark of the keyboard. Only for copies signed without the
    /// App Group, and only until their keyboard has reached the app in another way.
    private let trustsURLs: @MainActor () -> Bool
    private let isActive: @MainActor () -> Bool
    private let timeToRestore: @MainActor () -> TimeInterval
    /// How long to go on listening: people tap Done while they still say the last word.
    private let tail: Duration
    private let clock: () -> Date
    /// The user gave up while the dictation was starting.
    private var isDiscarded = false
    /// Of the dictation that starts or runs.
    private var id = UUID()
    /// Another app or a call holds the microphone.
    private var isInterrupted = false
    /// When the app last came to the front. Nil in the background.
    private var inFrontSince: Date?
    private var watch = AdviceWatch()
    private var standby: Task<Void, Never>?
    /// Until a discarded dictation is gone for good.
    private var regret: Task<Void, Never>?
    /// Keeps the app awake during a background foreign-language check, question, or download.
    private var offerBackgroundTask: BackgroundTask?
    private var observers: [NSObjectProtocol] = []

    init(
        dictation: Dictation,
        packs: LanguagePacks,
        settings: SettingsStore,
        microphone: AudioCapture,
        shared: SharedState,
        activity: LiveActivity?,
        haptics: Haptics? = nil,
        trustsURLs: @escaping @MainActor () -> Bool = { false },
        isActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
        timeToRestore: @escaping @MainActor () -> TimeInterval = { Discarding.timeToRestore },
        tail: Duration = .milliseconds(250),
        clock: @escaping () -> Date = { .now }
    ) {
        self.dictation = dictation
        self.packs = packs
        self.settings = settings
        self.microphone = microphone
        self.shared = shared
        self.activity = activity
        self.haptics = haptics
        self.trustsURLs = trustsURLs
        self.isActive = isActive
        self.timeToRestore = timeToRestore
        self.tail = tail
        self.clock = clock
        microphone.onPaused = { [weak self] in self?.onPaused($0) }
        microphone.beforeResuming = { [weak self] in self?.obeyKeyboard() }
        dictation.onSound = { [weak self] in self?.onSound($0) }
        dictation.onFull = { [weak self] in self?.finish($0) }
        dictation.offerSurface = { [weak self] in
            guard let self else { return .app }
            if !self.isActive(), !self.startedFromKeyboard, self.activity?.hasCurrent == true {
                return .liveActivity
            }
            return .app
        }
        dictation.onOfferChanged = { [weak self] offer in self?.onOfferChanged(offer) }
        dictation.onOfferEnded = { [weak self] offer in self?.onOfferEnded(offer) }
        dictation.onForeignCheckNone = { [weak self] in self?.onForeignCheckNone() }
        dictation.onCorrected = { [weak self] in self?.feel(.achieved) }
        observeRequests()
    }

    /// The app plays while the user is on its screen. In its own field the keyboard is the one they use.
    func feel(_ haptic: Haptic) {
        if isActive(), !isForOwnField { haptics?.play(haptic) }
    }

    /// The first sound of the dictation `started` has arrived.
    private func onFirstSound(of started: UUID) {
        if started == id, dictation.state.phase != .transcribing { feel(.listening) }
    }

    private func observeRequests() {
        let center = NotificationCenter.default
        observers = [
            center.observe(UIApplication.didBecomeActiveNotification) { [weak self] _ in self?.onActive() },
            center.observe(UIApplication.didEnterBackgroundNotification) { [weak self] _ in
                self?.inFrontSince = nil
            },
            center.observe(DarwinNotification.keyboardAppeared.name) { [weak self] _ in self?.resume() },
            center.observe(DarwinNotification.startRequested.name) { [weak self] _ in self?.takeStandbyRequest() },
            center.observe(DarwinNotification.ordered.name) { [weak self] _ in self?.obeyKeyboard() },
        ]
    }

    // MARK: - Requests

    private func onActive() {
        if inFrontSince == nil { inFrontSince = .now }
        shared.isMicrophoneAllowed = microphone.isPermitted
        resume()
        dictation.resumeOfferIfNeeded()
        if takeRequest() == nil { microphone.prepare() }
    }

    /// Nobody reaches the keyboard within the first second, but the system may be late to tell that the app is active.
    private func isFromHere(_ request: SharedState.Start) -> Bool {
        inFrontSince.map { request.askedAt > $0 + 1 } ?? false
    }

    private func resume() {
        obeyKeyboard()
        microphone.resume()
    }

    /// Carries out what the user decided in the keyboard, perhaps while iOS had suspended the app. Nothing
    /// else may go on with the dictation before that.
    @discardableResult
    func obeyKeyboard() -> Task<Void, Never>? {
        if let answer = shared.foreignAnswer {
            shared.foreignAnswer = nil
            if dictation.state.foreignOffer?.recordingID == answer.recordingID {
                if answer.choice == .decline { dictation.declineOffer() }
                if answer.choice == .end { dictation.endOffer() }
            }
        }
        if dictation.state.restorableUntil != nil {
            if shared.orders.finishTarget(id) != nil { return restore() }
            // The next dictation runs in the keyboard.
            if shared.orders.isDiscarded(id) { forgetDiscarded() }
            return nil
        }
        guard dictation.state.phase == .recording else { return nil }
        if shared.orders.isDiscarded(id) {
            discard()
            return nil
        }
        return shared.orders.finishTarget(id) == nil ? nil : finish()
    }

    /// iOS refuses the microphone until the app is active, so earlier requests wait for that.
    @discardableResult
    func takeRequest() -> Task<Void, Never>? {
        guard isActive() else { return nil }
        if let request = shared.startRequest.take() { return Task { await start(request) } }
        return shared.toggleRequest.take() ? toggle() : nil
    }

    /// Only a standby can start in the background.
    @discardableResult
    func takeStandbyRequest() -> Task<Void, Never>? {
        guard standsByUntil != nil, let request = shared.keyboardRequest.take() else { return nil }
        return Task { await start(request) }
    }

    @discardableResult
    func open(_ url: URL) -> Task<Void, Never>? {
        guard url.scheme == AppURL.start.scheme, url.host() == AppURL.start.host() else { return nil }
        switch url.path() {
        case AppURL.finish.path():
            // The keyboard opens the app only to wake it.
            return obeyKeyboard()
        case AppURL.foreignAdd.path():
            if let answer = shared.foreignAnswer,
                answer.choice == .accept,
                let offer = shared.foreignOffer,
                offer.recordingID == answer.recordingID
            {
                shared.foreignAnswer = nil
                shared.foreignOffer = nil
                dictation.adoptOfferFromKeyboard(offer, folders: [.app, .keyboard])
            }
            return nil
        case AppURL.start.path():
            // Without the keyboard's mark the URL only opens the app.
            let marked = shared.keyboardRequest.take()
            Diary.note("app: opened by a URL, marked \(marked != nil)")
            guard let request = marked ?? (trustsURLs() ? SharedState.Start(id: UUID(), target: TextTarget()) : nil)
            else { return nil }
            // A keyboard that does not see the running dictation can only ask for another one.
            if marked == nil, dictation.state.phase == .recording { return finish() }
            shared.startRequest.leave(request)
            return takeRequest()
        default:
            return nil
        }
    }

    @discardableResult
    func toggle() -> Task<Void, Never>? {
        if let finishing = obeyKeyboard() { return finishing }
        if dictation.state.phase == .recording { return finish() }
        return Task { await start() }
    }

    /// For intents, which may run in the background. False when only the opened app can go on.
    func toggleFromIntent() async -> Bool {
        if let finishing = obeyKeyboard() {
            await finishing.value
            return true
        }
        if dictation.state.phase == .recording {
            await finish()?.value
            return true
        }
        if dictation.state.phase == .transcribing || isStarting { return true }
        // These need the user.
        guard microphone.isPermitted, await !packs.usableLanguages().isEmpty else { return false }
        if await start() {
            // Perhaps it was only a slip of the finger.
            if !isActive() { await activity?.open() }
            return true
        }
        if isAbandoned { return true }
        dictation.dismiss()
        return false
    }

    // MARK: - Dictation

    /// `request` is that of a keyboard, whose field waits for the text.
    @discardableResult
    func start(_ request: SharedState.Start? = nil) async -> Bool {
        guard dictation.state.phase == .idle, !isStarting else { return false }
        let requestedAt = ContinuousClock.now
        isForOwnField = request.map(isFromHere) ?? false
        startedFromKeyboard = request != nil && !isForOwnField
        isStarting = true
        isDiscarded = false
        isInterrupted = false
        // Its activity stays for this one, as iOS allows no new one in the background.
        regret?.cancel()
        dictation.withdrawOffer()
        id = request?.id ?? UUID()
        standby?.cancel()
        defer { isStarting = false }
        Diary.note(
            "app: starts, for the keyboard \(request != nil), here \(isForOwnField), active \(isActive())"
        )
        shared.pending.expect(request?.target)
        dictation.dismiss()
        let languages = await packs.usableLanguages()
        guard !languages.isEmpty else {
            return fail(settings.value.languages.isEmpty ? .noLanguage : .languageNotReady)
        }
        if !microphone.isPermitted {
            guard await requestMicrophone() else { return fail(.microphoneDenied) }
        }
        if isAbandoned { return abandonStart() }
        // First, because iOS lets an intent record in the background only while a Live Activity shows it.
        await activity?.start()
        if isActive(), !isForOwnField { haptics?.prepare() }
        let sink = Self.timed(dictation.open(languages, id: id), since: requestedAt) { [weak self, id] in
            Task { @MainActor in self?.onFirstSound(of: id) }
        }
        do {
            // A standby would keep the music quiet for minutes.
            let quietsOthers = settings.value.standbyMinutes == 0
            try await microphone.start(settings.value.microphone, quietingOthers: quietsOthers, into: sink)
        } catch {
            if isAbandoned { return abandonStart() }
            return fail(.microphoneFailed)
        }
        if isAbandoned { return abandonStart() }
        watch = AdviceWatch()
        standsByUntil = nil
        dictation.onRecordingStarted()
        return true
    }

    private var isAbandoned: Bool { isDiscarded || shared.orders.isDiscarded(id) }

    private func abandonStart() -> Bool {
        isDiscarded = true
        microphone.stop()
        dictation.discard()
        standsByUntil = nil
        if !offerAgain() { activity?.discard() }
        return false
    }

    /// `ending` tells why, if it was not the user.
    @discardableResult
    func finish(_ ending: Ending? = nil) -> Task<Void, Never>? {
        guard dictation.state.phase == .recording else { return nil }
        if shared.orders.isDiscarded(id) {
            discard()
            return nil
        }
        // Without an order the text stays with the field where dictation started.
        if let target = shared.orders.finishTarget(id) { shared.pending.expect(target) }
        let requestedAt = ContinuousClock.now
        // Without the running microphone iOS would suspend the app before it is done.
        let time = BackgroundTask("transcribe")
        // Nobody hears the user during a pause, and the microphone must not come back.
        let isPaused = isInterrupted
        if isPaused { microphone.stop() }
        feel(.ended)
        dictation.onTranscribing()
        return transcribe(ending, since: requestedAt, time) { [self] in
            if isPaused { return false }
            try? await Task.sleep(for: tail)
            return releaseMicrophone()
        }
    }

    /// `hearTheEnd` returns whether the microphone stays open.
    private func transcribe(
        _ ending: Ending? = nil,
        since requestedAt: ContinuousClock.Instant,
        _ time: BackgroundTask,
        hearTheEnd: @escaping @MainActor () async -> Bool
    ) -> Task<Void, Never> {
        Task {
            await activity?.showTranscribing()
            let standsBy = await hearTheEnd()
            await dictation.finish(ending)
            Self.log("Done to text", since: requestedAt)
            let succeeded = dictation.state.error == nil
            Diary.note("app: finished, error \(dictation.state.error.map(String.init(describing:)) ?? "none")")
            feel(succeeded ? .written : .failed)
            // It may have ended meanwhile.
            if standsBy, let standsByUntil {
                await activity?.showStandby(until: standsByUntil, after: dictation.state)
            } else if dictation.isCheckingForeign, !isActive(), !startedFromKeyboard, activity?.hasCurrent == true {
                await activity?.showOutcomePendingOffer(dictation.state)
                beginOfferBackgroundTask("foreignCheck") { [dictation, activity] in
                    guard dictation.isCheckingForeign else { return }
                    dictation.endOffer()
                    Task { await activity?.finish(dictation.state) }
                }
            } else {
                await activity?.finish(dictation.state)
                if !isActive() { await dictation.unloadIfIdle() }
            }
            offerAgain()
            await dictation.copyIfWaiting()
            time.end()
        }
    }

    // MARK: - Foreign language offer

    func acceptOfferFromIntent() {
        beginOfferBackgroundTask("foreignDownload") { [weak self] in
            self?.dictation.pauseOfferForSuspension()
        }
        dictation.acceptOffer()
    }

    func declineOffer() {
        dictation.declineOffer()
    }

    func copyOffer() {
        dictation.copyOffer()
        Task { await activity?.dismissCorrection() }
    }

    func undoOffer() {
        dictation.undoOffer()
        feel(.restored)
    }

    private func beginOfferBackgroundTask(_ name: String, onExpire: @escaping @MainActor () -> Void) {
        offerBackgroundTask?.end()
        offerBackgroundTask = BackgroundTask(name, onExpire: onExpire)
    }

    private func endOfferBackgroundTask() {
        offerBackgroundTask?.end()
        offerBackgroundTask = nil
    }

    private func onOfferChanged(_ offer: ForeignOffer) {
        guard offer.surface == .liveActivity else { return }
        let shouldEndTask: Bool
        switch offer.step {
        case .asking:
            shouldEndTask = false
            // The question stays on the Lock Screen when iOS suspends the app.
            beginOfferBackgroundTask("foreignAsk") { [weak self] in self?.endOfferBackgroundTask() }
        case .downloading where !offer.needsResume:
            shouldEndTask = false
            if offerBackgroundTask == nil {
                beginOfferBackgroundTask("foreignDownload") { [weak self] in
                    self?.dictation.pauseOfferForSuspension()
                }
            }
        case .downloading, .offline, .done, .failed:
            shouldEndTask = true
        case .reading:
            shouldEndTask = false
        }
        Task {
            await activity?.showForeignOffer(offer)
            if shouldEndTask { endOfferBackgroundTask() }
        }
    }

    private func onOfferEnded(_ offer: ForeignOffer) {
        endOfferBackgroundTask()
        if offer.surface == .liveActivity { activity?.discard() }
        if !isActive() { Task { await dictation.unloadIfIdle() } }
    }

    private func onForeignCheckNone() {
        guard !isActive(), !startedFromKeyboard, activity?.hasCurrent == true else { return }
        endOfferBackgroundTask()
        Task {
            await activity?.finish(dictation.state)
            await dictation.unloadIfIdle()
        }
    }

    /// Also stops a dictation that is only starting, and ends a standby.
    func discard() {
        if isStarting {
            isDiscarded = true
            return
        }
        guard dictation.state.phase == .recording else { return endStandby() }
        let time = timeToRestore()
        // The app may have been suspended ever since.
        let orderedAt = shared.orders.discardedAt(id)
        let isLate = orderedAt.map { Date.now.timeIntervalSince($0) > time } ?? false
        microphone.stop()
        feel(.discarded)
        dictation.discard(restorableUntil: isLate ? nil : clock() + time)
        if isLate { dictation.forgetDiscarded() }
        if dictation.state.restorableUntil != nil {
            waitForRegret(time)
        } else if !offerAgain() {
            activity?.discard()
        }
    }

    /// The dictation after the discarded one was a slip or a few words, so all of the time to restore begins anew.
    /// False if there is nothing to restore.
    @discardableResult
    private func offerAgain() -> Bool {
        let time = timeToRestore()
        guard let old = dictation.offerAgain(until: clock() + time) else { return false }
        id = old
        waitForRegret(time)
        return true
    }

    private func waitForRegret(_ seconds: TimeInterval) {
        // Without the running microphone iOS would suspend the app.
        let time = BackgroundTask("discarded")
        regret?.cancel()
        regret = Task {
            defer { time.end() }
            // A standby shows that the microphone is open.
            if !Task.isCancelled, standsByUntil == nil { await activity?.showDiscarded() }
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            forgetDiscarded()
            if !isActive() { await dictation.unloadIfIdle() }
        }
    }

    /// Goes on as if the user had finished the dictation instead of discarding it. The microphone stays as it is: off,
    /// or standing by.
    @discardableResult
    func restore() -> Task<Void, Never>? {
        guard !isStarting, dictation.restore() else { return nil }
        feel(.restored)
        let requestedAt = ContinuousClock.now
        let time = BackgroundTask("transcribe")
        regret?.cancel()
        // Without an order the text stays with the field where dictation started.
        if let target = shared.orders.finishTarget(id) { shared.pending.expect(target) }
        return transcribe(since: requestedAt, time) { [self] in standsByUntil != nil }
    }

    private func forgetDiscarded() {
        guard dictation.forgetDiscarded() else { return }
        regret?.cancel()
        if dictation.state.phase == .idle, !isStarting, standsByUntil == nil { activity?.discard() }
    }

    func endStandby() {
        guard standsByUntil != nil else { return }
        standby?.cancel()
        standsByUntil = nil
        microphone.stop()
        // While transcribing it still has to show the outcome.
        if dictation.state.phase == .idle { activity?.discard() }
        if !isActive() { Task { await dictation.unloadIfIdle() } }
    }

    /// The note was deleted, so nothing may show its text any more.
    func forget(_ note: Note) {
        shared.pending.forget(note.text)
        if dictation.forget(note) { forgetOutcome() }
    }

    func forgetAll(recordings: [RecordingFolder], inbox: NoteInbox) {
        forgetDiscarded()
        dictation.forgetAll(recordings: recordings, inbox: inbox)
        forgetOutcome()
    }

    private func forgetOutcome() {
        Task { await activity?.forgetOutcome() }
    }

    /// Asks the user the first time.
    @discardableResult
    func requestMicrophone() async -> Bool {
        let isAllowed = await microphone.requestPermission()
        shared.isMicrophoneAllowed = isAllowed
        return isAllowed
    }

    /// Keeps the microphone open if the next dictation is likely to come from the keyboard too.
    private func releaseMicrophone() -> Bool {
        let minutes = settings.value.standbyMinutes
        guard minutes > 0, shared.pending.expected != nil, !isInterrupted else {
            microphone.stop()
            return false
        }
        microphone.standBy()
        standsByUntil = clock() + Double(minutes) * 60
        standby = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            if !Task.isCancelled { endStandby() }
        }
        return true
    }

    private func onPaused(_ isPaused: Bool) {
        isInterrupted = isPaused
        guard dictation.state.phase == .recording else { return endStandby() }
        dictation.onPaused(isPaused)
        Task { await activity?.showPaused(isPaused) }
    }

    private func onSound(_ advice: SoundAdvice?) {
        activity?.showVoice(dictation.levels)
        guard settings.value.microphone == .automatic, microphone.usesHeadset else { return }
        if watch.shouldSwitch(advice, now: clock()) { microphone.switchToPhone() }
    }

    private func fail(_ error: DictationError) -> Bool {
        dictation.fail(error)
        endStandby()
        if !offerAgain() { activity?.discard() }
        feel(.failed)
        return false
    }

    // MARK: - Speed

    /// Logs how long the user waited for the first sound.
    private nonisolated static func timed(
        _ sink: @escaping SampleSink,
        since start: ContinuousClock.Instant,
        onFirst: @escaping @Sendable () -> Void
    ) -> SampleSink {
        let isFirst = OSAllocatedUnfairLock(initialState: true)
        return { samples in
            sink(samples)
            let logs = isFirst.withLock { isFirst in
                defer { isFirst = false }
                return isFirst
            }
            if logs {
                log("Tap to first sound", since: start)
                onFirst()
            }
        }
    }

    private nonisolated static func log(_ step: String, since start: ContinuousClock.Instant) {
        let milliseconds = (ContinuousClock.now - start) / .milliseconds(1)
        Diary.note("app: \(step), \(Int(milliseconds)) ms")
    }
}
