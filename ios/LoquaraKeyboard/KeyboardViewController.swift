import UIKit

/// Minimal, ultra-fast voice input keyboard extension styled after desktop Loquara.
///
/// iOS forbids microphone access inside keyboard extensions, so tapping the
/// mic trigger opens the main app via `loquara://record/toggle` (or the user
/// presses Action Button / Control Center widget). When decoding finishes,
/// Darwin notification wakes this keyboard and commits the transcript into
/// the active text field AT MOST ONCE via `LoquaraShared.consumePendingUtterance()`.
final class KeyboardViewController: UIInputViewController {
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

    private let statusPill = UIView()
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private let recordButton = UIButton(type: .system)
    private let pasteLastButton = UIButton(type: .system)
    private let nextKeyboardButton = UIButton(type: .system)

    private var temporaryStatusWorkItem: DispatchWorkItem?

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        registerDarwinObserver()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
        insertPendingIfAny()
    }

    deinit {
        temporaryStatusWorkItem?.cancel()
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque()
        )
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

        // Main Record / Stop button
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
        recordButton.addTarget(self, action: #selector(onRecordTapped), for: .touchUpInside)

        // Paste last button
        var pasteConfig = UIButton.Configuration.filled()
        pasteConfig.title = "Wklej ostatnie"
        pasteConfig.cornerStyle = .capsule
        pasteConfig.baseBackgroundColor = surfaceRaised
        pasteConfig.baseForegroundColor = textMuted
        pasteConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        pasteConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .medium)
            return out
        }
        pasteLastButton.configuration = pasteConfig
        pasteLastButton.layer.borderWidth = 1
        pasteLastButton.layer.borderColor = pillBorder.cgColor
        pasteLastButton.layer.cornerRadius = 17
        pasteLastButton.clipsToBounds = true
        pasteLastButton.addTarget(self, action: #selector(onPasteLast), for: .touchUpInside)

        // Globe / next keyboard button
        var globeConfig = UIButton.Configuration.filled()
        globeConfig.title = "⌨"
        globeConfig.cornerStyle = .capsule
        globeConfig.baseBackgroundColor = surfaceRaised
        globeConfig.baseForegroundColor = textPrimary
        globeConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        nextKeyboardButton.configuration = globeConfig
        nextKeyboardButton.layer.borderWidth = 1
        nextKeyboardButton.layer.borderColor = pillBorder.cgColor
        nextKeyboardButton.layer.cornerRadius = 17
        nextKeyboardButton.clipsToBounds = true
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        let bottomRow = UIStackView(arrangedSubviews: [nextKeyboardButton, pasteLastButton])
        bottomRow.axis = .horizontal
        bottomRow.spacing = 12
        bottomRow.alignment = .center

        let stack = UIStackView(arrangedSubviews: [statusPill, recordButton, bottomRow])
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            view.heightAnchor.constraint(equalToConstant: 176),
        ])
    }

    @objc private func onRecordTapped() {
        let url = LoquaraShared.urlSchemeKeyboard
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
        let last = LoquaraShared.lastText
        guard !last.isEmpty else { return }
        textDocumentProxy.insertText(last)
        showTransientStatus("Wklejono ✓", color: successColor)
    }

    private func refresh() {
        let rec = LoquaraShared.isRecording
        var recConfig = recordButton.configuration ?? UIButton.Configuration.filled()
        recConfig.title = rec ? "■  Zatrzymaj" : "●  Dyktuj"
        recConfig.baseBackgroundColor = rec ? recordingColor : accent
        recConfig.baseForegroundColor = accentText
        recordButton.configuration = recConfig
        recordButton.layer.borderWidth = rec ? 2 : 0
        recordButton.layer.borderColor = rec ? recordingSoft.cgColor : nil

        if rec {
            statusLabel.text = "Słucham w tle…"
            statusDot.backgroundColor = recordingColor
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
            textDocumentProxy.insertText(text + " ")
            showTransientStatus("Wklejono ✓", color: successColor)
        }
    }

    private func registerDarwinObserver() {
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observer,
            { _, obs, _, _, _ in
                guard let obs else { return }
                let vc = Unmanaged<KeyboardViewController>.fromOpaque(obs).takeUnretainedValue()
                DispatchQueue.main.async {
                    vc.refresh()
                    vc.insertPendingIfAny()
                }
            },
            LoquaraShared.stateChangedNotification,
            nil,
            .deliverImmediately
        )
    }
}
