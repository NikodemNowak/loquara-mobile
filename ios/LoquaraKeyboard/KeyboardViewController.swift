import AVFAudio
import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController, KeyboardHost {
    private static let receiveOnce: Void = DarwinNotification.stateChanged.startReceiving()

    /// iOS makes a new keyboard for every field, often in the same process.
    private static let core = RustSpeechCore(root: AppGroup.packs, savesMemory: true)

    private let shared = SharedState.group
    private let microphone = WebMicrophone()
    private lazy var model = makeModel()
    private lazy var router = DictationRouter(model: model, shared: shared, host: self)
    nonisolated(unsafe) private var observer: NSObjectProtocol?
    private var height: NSLayoutConstraint?
    private(set) lazy var haptics = makeHaptics()

    /// The text around the cursor changed, or another field took over.
    var onTextChange: () -> Void = {}

    override func viewDidLoad() {
        super.viewDidLoad()
        // Turns off the microphone that iOS shows below keyboards.
        hasDictationKey = true
        MemoryUse.log("when the keyboard loads")
        model.haptics = haptics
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
        // Without the App Group it has no language packs, so the app records anyway.
        if AppGroup.isAvailable { view.insertSubview(microphone.view, at: 0) }

        _ = Self.receiveOnce
        observer = NotificationCenter.default.observe(DarwinNotification.stateChanged.name) { [weak self] _ in
            self?.router.onStateChanged()
            self?.followField()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.needsGlobe = needsInputModeSwitchKey
        model.hasFullAccess = hasFullAccess
        if hasFullAccess { KeyboardAccess.leaveWord() }
        router.onAppear()
        model.watch()
        onTextChange()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Only now the field is known for certain.
        router.onStateChanged()
        followField()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        height?.constant = KeyboardMetrics(traitCollection).height
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        onTextChange()
        followField()
    }

    /// What the strip may offer depends on the field.
    private func followField() {
        model.isSecureField = textDocumentProxy.isSecureTextEntry ?? false
        model.canReplace =
            shared.lastInsertion?.canBeReplaced(
                before: textDocumentProxy.documentContextBeforeInput,
                selected: textDocumentProxy.selectedText,
                in: document
            ) ?? false
    }

    /// Puts the corrected text where the first one was inserted, or else at the cursor.
    func useCorrection() {
        guard let offer = model.foreignOffer, offer.step == .done else { return }
        followField()
        var previous = textDocumentProxy.documentContextBeforeInput
        if model.canReplace, let old = shared.lastInsertion?.text {
            previous = previous.map { String($0.dropLast(old.count)) }
            for _ in 0..<old.count { deleteBackward() }
        }
        type(offer.text, after: previous?.last)
        model.finishForeignOffer()
    }

    private func type(_ text: String, after previous: Character?) {
        let inserted = model.settings.value.style.insertion(of: text, after: previous)
        insert(inserted)
        let isSecret = textDocumentProxy.isSecureTextEntry ?? false
        shared.lastInsertion = isSecret ? nil : SharedState.Insertion(text: inserted, document: document)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.stopWatching()
        model.leaveHaptics()
        let time = ExtraTime("transcribe")
        Task {
            await model.dictation.dismiss()
            time.end()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        MemoryUse.log("when the keyboard is gone")
    }

    func toggleDictation() {
        if model.status.phase == .recording { model.userEnds() } else { model.userStarts() }
        router.toggle()
    }

    func discard() {
        model.userDiscards()
        router.discard()
    }

    func restore() {
        model.userRestores()
        router.restore()
    }

    func acceptForeignOffer() {
        guard model.prepareAcceptForeignOffer() != nil else { return }
        open(AppURL.foreignAdd)
    }

    func pasteLastNote() {
        guard !router.insertLast(), !AppGroup.isAvailable, let text = UIPasteboard.general.string else { return }
        // Without word from the app the clipboard is the only link to it.
        insertDictated(text)
    }

    func insert(_ text: String) {
        textDocumentProxy.insertText(text)
    }

    func deleteBackward() {
        textDocumentProxy.deleteBackward()
    }

    /// Only a keyboard with full access can be felt.
    private func makeHaptics() -> Haptics {
        .keyboard(SystemHaptics(), model: model) { [weak self] in self?.hasFullAccess ?? false }
    }

    private func makeModel() -> KeyboardModel {
        let settings = SettingsStore()
        let dictation = KeyboardDictation(
            core: Self.core,
            microphone: microphone,
            settings: settings,
            shared: shared,
            inbox: .group,
            recordings: .keyboard,
            recognition: RecognitionGuard(defaults: shared.defaults),
            copy: { UIPasteboard.general.copyByItself($0) }
        )
        return KeyboardModel(settings: settings, dictation: dictation, shared: shared, signal: .group)
    }

    /// `extensionContext.open` does nothing in a keyboard, but one of its responders is the application.
    func open(_ url: URL) {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url) { Diary.note("keyboard: opens the app, \($0)") }
                return
            }
            responder = current.next
        }
        Diary.note("keyboard: found no way to open the app")
    }

    // MARK: - KeyboardHost

    /// The app asks for the microphone, and iOS gives it to a keyboard only with full access. A keyboard that
    /// was already running when the user allowed the microphone still sees the old answer, but the app knows.
    var canRecord: Bool {
        let isPermitted = AVAudioApplication.shared.recordPermission == .granted || shared.isMicrophoneAllowed
        Diary.note("keyboard: full access \(hasFullAccess), group \(AppGroup.isAvailable), microphone \(isPermitted)")
        return hasFullAccess && AppGroup.isAvailable && isPermitted
    }

    var isOnScreen: Bool { view.window != nil }

    /// Not read as a property: iOS sometimes has none, and Swift would crash on the missing value.
    var document: UUID? {
        let getter = #selector(getter: UITextDocumentProxy.documentIdentifier)
        guard textDocumentProxy.responds(to: getter) else { return nil }
        return textDocumentProxy.perform(getter)?.takeUnretainedValue() as? UUID
    }

    func insertDictated(_ text: String) {
        Diary.note("keyboard: inserts text")
        type(text, after: textDocumentProxy.documentContextBeforeInput?.last)
    }
}
