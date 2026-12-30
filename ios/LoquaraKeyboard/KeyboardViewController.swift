import SwiftUI
import UIKit

/// iOS forbids the microphone in keyboards, so dictation runs in the app: the keyboard opens it, the
/// user comes back and speaks, and finishing takes only a Darwin notification. The app announces the
/// text the same way, and the keyboard inserts it.
final class KeyboardViewController: UIInputViewController {
    private static let height: CGFloat = 216

    /// How long the app gets to react before it counts as closed.
    private static let patience: TimeInterval = 1.5

    private static let receiveOnce: Void = DarwinNotification.stateChanged.startReceiving()

    private let model = KeyboardModel(shared: .group)
    private let shared = SharedState.group
    private var observer: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()
        // Otherwise iOS shows its own microphone below this keyboard.
        hasDictationKey = true
        let hosting = UIHostingController(rootView: KeyboardView(model: model, controller: self))
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.didMove(toParent: self)
        let height = view.heightAnchor.constraint(equalToConstant: Self.height)
        height.priority = .init(999)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])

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
        insertPendingText()
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func toggleDictation() {
        guard shared.status.phase == .recording else {
            shared.keyboardRequest.leave()
            open(AppURL.toggle)
            return
        }
        DarwinNotification.finishRequested.post()
        ifStillRecording { $0.open(AppURL.finish) }
    }

    func discard() {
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
