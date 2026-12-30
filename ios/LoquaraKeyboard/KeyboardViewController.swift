import UIKit

/// Minimal, ultra-fast voice input keyboard extension styled after desktop Loquara.
///
/// iOS forbids microphone access inside keyboard extensions, so tapping the
/// mic trigger opens the main app via `loquara://record/toggle` (or the user
/// presses Action Button / Control Center widget). The app keeps recording in
/// the background, so stopping only needs a Darwin notification and the user
/// stays in the current app. When decoding finishes,
/// Darwin notification wakes this keyboard and commits the transcript into
/// the active text field AT MOST ONCE via `LoquaraShared.consumePendingUtterance()`.
final class KeyboardViewController: UIInputViewController {
    private final class ObserverBox {
        weak var controller: KeyboardViewController?
        init(_ controller: KeyboardViewController) {
            self.controller = controller
        }
    }

    private static let observerLock = NSLock()
    private static var observerRegistry: [UnsafeMutableRawPointer: ObserverBox] = [:]

    private let bgColor = UIColor(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x14 / 255.0, alpha: 1.0)
    private let pillBg = UIColor(red: 0x10 / 255.0, green: 0x10 / 255.0, blue: 0x10 / 255.0, alpha: 0.94)
    private let pillBorder = UIColor.white.withAlphaComponent(0.17)
    private let surfaceRaised = UIColor(red: 0x24 / 255.0, green: 0x24 / 255.0, blue: 0x24 / 255.0, alpha: 1.0)
    private let textPrimary = UIColor(red: 0xF4 / 255.0, green: 0xF4 / 255.0, blue: 0xF4 / 255.0, alpha: 1.0)
    private let textMuted = UIColor(red: 0xAC / 255.0, green: 0xAC / 255.0, blue: 0xAC / 255.0, alpha: 1.0)
    private let accent = UIColor(red: 0xEC / 255.0, green: 0xEC / 255.0, blue: 0xEC / 255.0, alpha: 1.0)
    private let accentText = UIColor(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x14 / 255.0, alpha: 1.0)
    private let recordingColor = UIColor(red: 0xE6 / 255.0, green: 0x97 / 255.0, blue: 0x9B / 255.0, alpha: 1.0)
    private let recordingSoft = UIColor(red: 0x38 / 255.0, green: 0x25 / 255.0, blue: 0x29 / 255.0, alpha: 1.0)
    private let successColor = UIColor(red: 0xA8 / 255.0, green: 0xCC / 255.0, blue: 0xB0 / 255.0, alpha: 1.0)
    private let warningColor = UIColor(red: 0xE0 / 255.0, green: 0xC4 / 255.0, blue: 0x9A / 255.0, alpha: 1.0)

    private let statusPill = UIView()
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private let fullAccessHintLabel = UILabel()
    private let recordButton = UIButton(type: .system)
    private let pasteLastButton = UIButton(type: .system)
    private let nextKeyboardButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let impactLight = UIImpactFeedbackGenerator(style: .light)

    private var temporaryStatusWorkItem: DispatchWorkItem?
    private var observerToken: UnsafeMutableRawPointer?

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        registerDarwinObserver()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        nextKeyboardButton.isHidden = !needsInputModeSwitchKey
        refresh()
        insertPendingIfAny()
    }

    deinit {
        temporaryStatusWorkItem?.cancel()
        unregisterDarwinObserver()
    }

    private func setupUI() {
        view.backgroundColor = bgColor

        // Status pill
        statusPill.backgroundColor = pillBg
        statusPill.layer.cornerRadius = 14
        statusPill.layer.borderWidth = 1
        statusPill.layer.borderColor = pillBorder.cgColor
        statusPill.translatesAutoresizingMaskIntoConstraints = false

        statusDot.layer.cornerRadius = 3.5
        statusDot.backgroundColor = successColor
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = textPrimary
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let pillStack = UIStackView(arrangedSubviews: [statusDot, statusLabel])
        pillStack.axis = .horizontal
        pillStack.spacing = 6
        pillStack.alignment = .center
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        statusPill.addSubview(pillStack)

        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 7),
            statusDot.heightAnchor.constraint(equalToConstant: 7),
            pillStack.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor, constant: 12),
            pillStack.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor, constant: -12),
            pillStack.topAnchor.constraint(equalTo: statusPill.topAnchor, constant: 6),
            pillStack.bottomAnchor.constraint(equalTo: statusPill.bottomAnchor, constant: -6),
        ])

        // Full Access inline warning hint
        fullAccessHintLabel.text = "Włącz pełny dostęp w Ustawieniach"
        fullAccessHintLabel.font = .systemFont(ofSize: 11, weight: .medium)
        fullAccessHintLabel.textColor = warningColor
        fullAccessHintLabel.textAlignment = .center
        fullAccessHintLabel.isHidden = hasFullAccess

        // Main Record / Stop button (>=44pt touch target)
        var recConfig = UIButton.Configuration.filled()
        recConfig.cornerStyle = .capsule
        recConfig.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 28, bottom: 13, trailing: 28)
        recConfig.baseBackgroundColor = accent
        recConfig.baseForegroundColor = accentText
        recConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 16, weight: .semibold)
            return out
        }
        recordButton.configuration = recConfig
        recordButton.accessibilityLabel = "Dyktuj"
        recordButton.accessibilityHint = "Otwiera aplikację Loquara i rozpoczyna lub zatrzymuje nagrywanie offline."
        recordButton.addTarget(self, action: #selector(onRecordTapped), for: .touchUpInside)

        // Paste last button (>=44pt touch target, clean UIButton.Configuration border)
        var pasteConfig = UIButton.Configuration.filled()
        pasteConfig.title = "Wklej ostatnie"
        pasteConfig.cornerStyle = .capsule
        pasteConfig.baseBackgroundColor = surfaceRaised
        pasteConfig.baseForegroundColor = textPrimary
        pasteConfig.background.strokeColor = pillBorder
        pasteConfig.background.strokeWidth = 1
        pasteConfig.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        pasteConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .medium)
            return out
        }
        pasteLastButton.configuration = pasteConfig
        pasteLastButton.accessibilityLabel = "Wklej ostatnie"
        pasteLastButton.accessibilityHint = "Wkleja ostatnią transkrypcję w miejscu kursora."
        pasteLastButton.addTarget(self, action: #selector(onPasteLast), for: .touchUpInside)

        // Globe / next keyboard button (SF Symbol, >=44pt touch target)
        var globeConfig = UIButton.Configuration.filled()
        globeConfig.image = UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        globeConfig.cornerStyle = .capsule
        globeConfig.baseBackgroundColor = surfaceRaised
        globeConfig.baseForegroundColor = textPrimary
        globeConfig.background.strokeColor = pillBorder
        globeConfig.background.strokeWidth = 1
        globeConfig.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        nextKeyboardButton.configuration = globeConfig
        nextKeyboardButton.accessibilityLabel = "Następna klawiatura"
        nextKeyboardButton.accessibilityHint = "Przełącza na kolejną włączoną klawiaturę."
        nextKeyboardButton.isHidden = !needsInputModeSwitchKey
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        var deleteConfig = globeConfig
        deleteConfig.image = UIImage(systemName: "delete.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        deleteButton.configuration = deleteConfig
        deleteButton.accessibilityLabel = "Usuń znak"
        deleteButton.addTarget(self, action: #selector(onDelete), for: .touchUpInside)

        let bottomRow = UIStackView(arrangedSubviews: [nextKeyboardButton, pasteLastButton, deleteButton])
        bottomRow.axis = .horizontal
        bottomRow.spacing = 12
        bottomRow.alignment = .center

        let stack = UIStackView(arrangedSubviews: [statusPill, fullAccessHintLabel, recordButton, bottomRow])
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(stack)
        let heightConstraint = view.heightAnchor.constraint(equalToConstant: 184)
        heightConstraint.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            recordButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            pasteLastButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            deleteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            deleteButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            nextKeyboardButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            nextKeyboardButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            heightConstraint,
        ])
    }

    private func triggerLightHaptic() {
        guard hasFullAccess else { return }
        impactLight.impactOccurred()
    }

    @objc private func onRecordTapped() {
        triggerLightHaptic()
        guard LoquaraShared.isRecording else {
            LoquaraShared.authorizeKeyboardRequest()
            openApp(LoquaraShared.urlSchemeKeyboard)
            return
        }
        LoquaraShared.requestStop()
        // No reaction means the app is not running any more: open it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, LoquaraShared.isRecording else { return }
            self.openApp(LoquaraShared.urlSchemeStop)
        }
    }

    @objc private func onDelete() {
        textDocumentProxy.deleteBackward()
    }

    private func openApp(_ url: URL) {
        if let context = extensionContext {
            context.open(url) { [weak self] opened in
                if !opened {
                    DispatchQueue.main.async {
                        self?.openViaResponderChain(url)
                    }
                }
            }
            return
        }
        openViaResponderChain(url)
    }

    private func openViaResponderChain(_ url: URL) {
        var responder: UIResponder? = self
        while let current = responder {
            if let app = current as? UIApplication {
                app.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
    }

    @objc private func onPasteLast() {
        triggerLightHaptic()
        var last = LoquaraShared.lastText
        if last.isEmpty, !LoquaraShared.isAppGroupAvailable {
            // Without a shared container the clipboard is the only link to the app.
            last = UIPasteboard.general.string ?? ""
        }
        guard !last.isEmpty else {
            showTransientStatus("Brak transkrypcji", color: warningColor)
            return
        }
        insertSmartText(last)
        showTransientStatus("Wklejono ✓", color: successColor)
    }

    private func insertSmartText(_ rawText: String) {
        let clean = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if let before = textDocumentProxy.documentContextBeforeInput,
           let lastChar = before.last,
           !lastChar.isWhitespace,
           !lastChar.isNewline {
            textDocumentProxy.insertText(" " + clean)
        } else {
            textDocumentProxy.insertText(clean)
        }
    }

    private func refresh() {
        let rec = LoquaraShared.isRecording
        let transcribing = !rec && LoquaraShared.isTranscribing
        var recConfig = recordButton.configuration ?? UIButton.Configuration.filled()
        recConfig.title = rec ? "■  Zatrzymaj" : "●  Dyktuj"
        recConfig.baseBackgroundColor = rec ? recordingColor : accent
        recConfig.baseForegroundColor = accentText
        recConfig.background.strokeColor = rec ? recordingSoft : .clear
        recConfig.background.strokeWidth = rec ? 2 : 0
        recordButton.configuration = recConfig
        recordButton.isEnabled = !transcribing
        recordButton.accessibilityLabel = rec ? "Zatrzymaj dyktowanie" : "Dyktuj"
        recordButton.accessibilityHint = rec
            ? "Kończy nagrywanie i wstawia tekst w miejscu kursora."
            : "Otwiera aplikację Loquara i rozpoczyna nagrywanie offline."

        fullAccessHintLabel.isHidden = hasFullAccess

        if rec {
            statusLabel.text = "Słucham w tle…"
            statusDot.backgroundColor = recordingColor
        } else if transcribing {
            statusLabel.text = "Dekodowanie…"
            statusDot.backgroundColor = warningColor
        } else {
            statusLabel.text = "Loquara · TinyASR"
            statusDot.backgroundColor = successColor
        }
    }

    private func showTransientStatus(_ text: String, color: UIColor) {
        temporaryStatusWorkItem?.cancel()
        statusLabel.text = text
        statusDot.backgroundColor = color

        let item = DispatchWorkItem { [weak self] in
            self?.refresh()
        }
        temporaryStatusWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: item)
    }

    private func insertPendingIfAny() {
        if let text = LoquaraShared.consumePendingUtterance(), !text.isEmpty {
            insertSmartText(text)
            showTransientStatus("Wklejono ✓", color: successColor)
        }
    }

    private func registerDarwinObserver() {
        unregisterDarwinObserver()
        let token = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
        observerToken = token

        Self.observerLock.lock()
        Self.observerRegistry[token] = ObserverBox(self)
        Self.observerLock.unlock()

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            token,
            { _, obs, _, _, _ in
                guard let obs else { return }
                KeyboardViewController.observerLock.lock()
                let box = KeyboardViewController.observerRegistry[obs]
                KeyboardViewController.observerLock.unlock()
                guard let vc = box?.controller else { return }
                DispatchQueue.main.async { [weak vc] in
                    guard let vc else { return }
                    vc.refresh()
                    if vc.view.window != nil {
                        vc.insertPendingIfAny()
                    }
                }
            },
            LoquaraShared.stateChangedNotification,
            nil,
            .deliverImmediately
        )
    }

    private func unregisterDarwinObserver() {
        guard let token = observerToken else { return }
        observerToken = nil
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            token
        )
        Self.observerLock.lock()
        Self.observerRegistry.removeValue(forKey: token)
        Self.observerLock.unlock()
        token.deallocate()
    }
}
