import Foundation

/// What the router needs from the keyboard on the screen.
@MainActor
protocol KeyboardHost: AnyObject {
    /// The keyboard may use the microphone itself.
    var canRecord: Bool { get }
    var isOnScreen: Bool { get }
    /// The field the keyboard types into.
    var document: UUID? { get }

    func open(_ url: URL)
    func insertDictated(_ text: String)
}

/// Dictates in the quickest way there is: in the app if it stands by, else within the keyboard, else in the
/// app, which the keyboard opens and the user leaves again to speak. Finishing in the app takes only a Darwin
/// notification. The app announces the text the same way, and the keyboard inserts it.
@MainActor
final class DictationRouter {
    private let model: KeyboardModel
    private let dictation: KeyboardDictation
    private let shared: SharedState
    /// How long the app gets to react before it is opened.
    private let patience: Duration
    private weak var host: KeyboardHost?
    private var appearance = UUID()
    /// Waits for the app to start.
    private var asking: Task<Void, Never>?
    /// Of the dictation last requested from the app.
    private var requestedID = UUID()

    init(model: KeyboardModel, shared: SharedState, host: KeyboardHost, patience: Duration = .seconds(1)) {
        self.model = model
        dictation = model.dictation
        self.shared = shared
        self.host = host
        self.patience = patience
        dictation.onText = { [weak self] in self?.insert($0, in: $1) ?? false }
        dictation.onUnavailable = { [weak self] in self?.recordInApp() }
        dictation.onWorthKeeping = { [weak self] in self?.forgetDiscardedInApp() }
    }

    func onAppear() {
        appearance = UUID()
        // The app may wait for the microphone after a call.
        DarwinNotification.keyboardAppeared.post()
        onStateChanged()
    }

    func onStateChanged() {
        // Other apps may hold keyboards that are not on the screen.
        if let host, host.isOnScreen, let text = shared.pending.take(at: here) { host.insertDictated(text) }
        model.refresh()
    }

    func toggle() {
        model.refresh()
        guard !dictation.isStarting, asking == nil else { return }
        switch model.status.phase {
        case .recording where dictation.status.phase == .recording:
            dictation.finish(isTapped: true, in: host?.document)
        case .recording:
            // It may have started anywhere, but the text is wanted here.
            if let id = model.status.id { shared.orders.finish(id, for: here) }
            announceFinish()
        case .transcribing:
            break
        case .idle:
            start()
        }
    }

    /// Also stops a dictation that is only starting.
    func discard() {
        if dictation.isStarting || dictation.status.phase == .recording { return dictation.discard() }
        asking?.cancel()
        asking = nil
        _ = shared.keyboardRequest.take()
        shared.orders.discard(shared.status.id ?? requestedID)
        DarwinNotification.ordered.post()
        model.refresh()
    }

    /// Brings back what was just discarded and puts its text here.
    func restore() {
        if dictation.restore(in: host?.document) != nil { return }
        model.refresh()
        guard model.appStatus.restorableUntil != nil, let id = model.appStatus.id else { return }
        shared.orders.restore(id, for: here)
        announceFinish()
        model.refresh()
    }

    /// Opens an app that does not answer because iOS suspended it.
    private func announceFinish() {
        DarwinNotification.ordered.post()
        Task {
            try? await Task.sleep(for: patience)
            if isAppRecording { host?.open(AppURL.finish) }
        }
    }

    /// The user asks for the text, so it may go anywhere. False if there is none.
    @discardableResult
    func insertLast() -> Bool {
        let text = shared.pending.takeAnywhere() ?? shared.lastNote
        if let text { host?.insertDictated(text) }
        model.refresh()
        return text != nil
    }

    /// The cursor may be in another field by now.
    private func insert(_ text: String, in document: UUID?) -> Bool {
        guard let host, TextTarget(keyboard: appearance, document: document).matches(here) else { return false }
        host.insertDictated(text)
        return true
    }

    private var here: TextTarget { TextTarget(keyboard: appearance, document: host?.document) }

    private var isAppRecording: Bool {
        model.refresh()
        return model.appStatus.phase == .recording
    }

    private func start() {
        guard model.appStatus.isStandingBy else { return startWithoutStandby() }
        leaveRequest()
        DarwinNotification.startRequested.post()
        asking = Task {
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled else { return }
            asking = nil
            // Taking the request back keeps a late app from recording too.
            if model.status.phase == .idle, shared.keyboardRequest.take() != nil { startWithoutStandby() }
        }
    }

    /// The dictation here is no slip, so the last one is gone for good.
    private func forgetDiscardedInApp() {
        model.refresh()
        guard model.appStatus.restorableUntil != nil, let id = model.appStatus.id else { return }
        // Otherwise the app has not even seen the first order yet.
        guard !shared.orders.isDiscarded(id) else { return }
        shared.orders.discard(id)
        DarwinNotification.ordered.post()
        model.refresh()
    }

    private func startWithoutStandby() {
        guard let host else { return }
        if !(host.canRecord && dictation.start(in: host.document)) { recordInApp() }
    }

    private func recordInApp() {
        leaveRequest()
        host?.open(AppURL.start)
    }

    private func leaveRequest() {
        requestedID = UUID()
        let target = TextTarget(document: host?.document)
        shared.keyboardRequest.leave(SharedState.Start(id: requestedID, target: target))
    }
}
