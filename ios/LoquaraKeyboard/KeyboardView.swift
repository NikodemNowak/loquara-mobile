import SwiftUI
import UIKit

struct KeyboardView: View {
    private static let barCount = 60

    let model: KeyboardModel
    weak var controller: KeyboardViewController?

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                if let language = model.languageName {
                    Button(language) { model.switchLanguage() }
                        .buttonStyle(KeyStyle(minWidth: 56))
                        .accessibilityLabel(localized("languages_dictate_in"))
                        .accessibilityValue(model.languageDescription)
                }
                key("doc.on.clipboard", "keyboard_paste_last") { controller?.pasteLastNote() }
                    .disabled(!model.hasNote)
                Spacer()
                if model.status.phase == .recording {
                    key("xmark", "record_discard") { controller?.discard() }
                }
                RecordControl(phase: model.status.phase) { controller?.toggleDictation() }
                    .disabled(model.dictation.isStarting)
            }
            .frame(minHeight: Theme.minimumTarget)

            Group {
                if model.dictation.status.phase == .recording {
                    VoiceBars(levels: Array(model.dictation.levels.suffix(Self.barCount)), color: Theme.recording)
                } else {
                    Text(model.message)
                        .font(Theme.captionFont)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 6) {
                if model.needsGlobe {
                    GlobeKey(controller: controller)
                        .frame(width: Theme.minimumTarget, height: Theme.minimumTarget)
                }
                Button(localized("keyboard_space")) { controller?.insert(" ") }
                    .buttonStyle(KeyStyle(minWidth: .infinity))
                key("delete.left", "keyboard_backspace") { controller?.deleteBackward() }
                    .buttonRepeatBehavior(.enabled)
                key("return", "keyboard_enter") { controller?.insert("\n") }
            }
        }
        .padding(6)
        // Keys have a fixed height, so very large text would not fit.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func key(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(localized(title), systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(KeyStyle(minWidth: Theme.minimumTarget))
    }
}

private struct KeyStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let minWidth: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.bodyFont)
            .frame(minWidth: minWidth == .infinity ? nil : minWidth, minHeight: Theme.minimumTarget)
            .frame(maxWidth: minWidth == .infinity ? .infinity : nil)
            .background(Theme.key, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
            .opacity(configuration.isPressed || !isEnabled ? 0.4 : 1)
    }
}

/// Switches to the next keyboard, or lists all of them when held. Only UIKit events can do that.
private struct GlobeKey: UIViewRepresentable {
    weak var controller: KeyboardViewController?

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "globe"), for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = localized("keyboard_ios_next")
        button.addTarget(
            controller,
            action: #selector(UIInputViewController.handleInputModeList(from:with:)),
            for: .allTouchEvents
        )
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {}
}
