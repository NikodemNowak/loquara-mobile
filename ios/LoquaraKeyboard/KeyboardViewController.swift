import AVFAudio
import SwiftUI
import UIKit

/// Dictates within the keyboard where it can. Otherwise dictation runs in the app: the keyboard opens it,
/// the user comes back and speaks, and finishing takes only a Darwin notification. The app announces the
/// text the same way, and the keyboard inserts it.
final class KeyboardViewController: UIInputViewController {
    /// How long the app gets to react before it counts as closed.
    private static let patience: TimeInterval = 1.5

    private static let receiveOnce: Void = DarwinNotification.stateChanged.startReceiving()

    private let shared = SharedState.group
    private let microphone = WebMicrophone()
    private lazy var model = makeModel()
    private var observer: NSObjectProtocol?
    private var height: NSLayoutConstraint?

    /// The text around the cursor changed, or another field took over.
    var onTextChange: () -> Void = {}

    /// Otherwise iOS shows its own microphone below this keyboard.
    override var hasDictationKey: Bool {
        get { true }
        set {}
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        MemoryUse.log("when the keyboard loads")
        let hosting = UIHostingController(rootView: KeyboardView(model: model, controller: self))
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.didMove(toParent: self)
        let height = view.heightAnchor.constraint(equalToConstant: KeyboardMetrics(traitCollection).height)
        height.priority = .init(999)
        self.height = height
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])

        // Behind the keys, as it can record only while it is part of the screen.
        view.insertSubview(microphone.view, at: 0)

        _ = Self.receiveOnce
        observer = NotificationCenter.default.observe(DarwinNotification.stateChanged.name) { [weak self] _ in
            self?.onStateChanged()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.needsGlobe = needsInputModeSwitchKey
        model.hasFullAccess = hasFullAccess
        model.refresh()
        onTextChange()
        insertPendingText()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        height?.constant = KeyboardMetrics(traitCollection).height
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        onTextChange()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let time = ExtraTime("transcribe")
        Task {
            await model.dictation.dismiss()
            time.end()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func toggleDictation() {
        if model.dictation.status.phase == .recording {
            model.dictation.finish()
        } else if shared.status.phase == .recording {
            DarwinNotification.finishRequested.post()
            ifStillRecording { $0.open(AppURL.finish) }
        } else if !(canRecord && model.dictation.start()) {
            recordInApp()
        }
    }

    func discard() {
        if model.dictation.status.phase == .recording { return model.dictation.discard() }
        DarwinNotification.discardRequested.post()
        ifStillRecording { $0.shared.status = DictationStatus() }
    }

    func pasteLastNote() {
        // Without a shared container the clipboard is the only link to the app.
        let text = AppGroup.isAvailable ? shared.lastNote : UIPasteboard.general.string
        if let text { insertWithSpace(text) }
    }

    func insert(_ text: String) {
        textDocumentProxy.insertText(text)
    }

    func deleteBackward() {
        textDocumentProxy.deleteBackward()
    }

    private func makeModel() -> KeyboardModel {
        let settings = SettingsStore()
        let dictation = KeyboardDictation(
            core: RustSpeechCore(root: AppGroup.packs, savesMemory: true),
            microphone: microphone,
            settings: settings,
            shared: shared,
            inbox: .group,
            recognition: RecognitionGuard(defaults: shared.defaults),
            copy: { UIPasteboard.general.string = $0 }
        )
        dictation.onText = { [weak self] in
            self?.insertWithSpace($0)
            self?.model.refresh()
        }
        dictation.onUnavailable = { [weak self] in self?.recordInApp() }
        return KeyboardModel(settings: settings, dictation: dictation, shared: shared)
    }

    /// The app asks for the microphone, and iOS gives it to a keyboard only with full access.
    private var canRecord: Bool {
        hasFullAccess && AppGroup.isAvailable && AVAudioApplication.shared.recordPermission == .granted
    }

    private func recordInApp() {
        shared.keyboardRequest.leave()
        open(AppURL.toggle)
    }

    private func onStateChanged() {
        model.refresh()
        // Other apps may hold keyboards that are not on the screen.
        if view.window != nil { insertPendingText() }
    }

    private func insertPendingText() {
        if let text = shared.pending.take() { insertWithSpace(text) }
    }

    private func insertWithSpace(_ text: String) {
        let before = textDocumentProxy.documentContextBeforeInput?.last
        insert(before.map(\.isWhitespace) ?? true ? text : " " + text)
    }

    private func ifStillRecording(_ action: @escaping (KeyboardViewController) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in
            if let self, shared.status.phase == .recording { action(self) }
        }
    }

    private func open(_ url: URL) {
        guard let extensionContext else { return openThroughResponders(url) }
        extensionContext.open(url) { [weak self] isOpened in
            if !isOpened {
                DispatchQueue.main.async { self?.openThroughResponders(url) }
            }
        }
    }

    /// Keyboards may not open apps directly, but one of their responders is the application.
    private func openThroughResponders(_ url: URL) {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url)
                return
            }
            responder = current.next
        }
    }
}
