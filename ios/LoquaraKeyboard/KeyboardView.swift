import SwiftUI
import UIKit

/// The strip for dictation and the keys below it.
struct KeyboardView: View {
    @Environment(\.colorScheme) private var systemScheme
    @State private var isExplaining = false
    @State private var isDark = false

    let model: KeyboardModel
    weak var controller: KeyboardViewController?

    var body: some View {
        GeometryReader { area in
            let metrics = KeyboardMetrics(controller?.traitCollection ?? .current)
            VStack(spacing: 0) {
                KeyboardStrip(model: model, controller: controller, isExplaining: $isExplaining)
                    .frame(width: area.size.width, height: metrics.strip)
                Keys(
                    controller: controller,
                    languages: tags,
                    hasGlobe: model.needsGlobe,
                    onType: {
                        isExplaining = false
                        model.dismissForeignOffer()
                    }
                )
                .frame(height: max(0, area.size.height - metrics.strip - metrics.bottom))
            }
        }
        .foregroundStyle(Theme.text)
        // Some fields ask for a dark keyboard in a light app.
        .environment(\.colorScheme, isDark ? .dark : systemScheme)
        // Keys have a fixed height, so very large text would not fit.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .onAppear {
            isDark = controller?.textDocumentProxy.keyboardAppearance == .dark
        }
    }

    /// The languages to offer accents for. The keyboard knows their names even before the app shares them.
    private var tags: [String] {
        let shared = model.languages.map(\.tag)
        return shared.isEmpty ? model.settings.value.languages : shared
    }
}

private struct Keys: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    weak var controller: KeyboardViewController?
    let languages: [String]
    let hasGlobe: Bool
    let onType: () -> Void

    func makeUIView(context: Context) -> KeysView {
        let view = KeysView()
        view.controller = controller
        controller?.onTextChange = { [weak view] in view?.refresh() }
        return view
    }

    func updateUIView(_ view: KeysView, context: Context) {
        view.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        view.languages = languages
        view.hasGlobe = hasGlobe
        view.onType = onType
    }
}

/// From iOS 26 on, things that scroll grow blurred near the edge of the screen, and all of the strip is near.
private struct SharpEdges: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .all)
        } else {
            content
        }
    }
}

/// Above the keys: what to dictate in and how, then the voice, then a short word about the outcome.
private struct KeyboardStrip: View {
    private static let margin: CGFloat = 12

    let model: KeyboardModel
    weak var controller: KeyboardViewController?
    /// Tells why dictation needs full access.
    @Binding var isExplaining: Bool

    @State private var isChoosingStyle = false
    @State private var isErrorSeen = false
    /// The text that was just inserted, for a moment.
    @State private var result: String?

    private var status: DictationStatus { model.status }
    private var isRecording: Bool { status.phase == .recording || model.dictation.isStarting }

    var body: some View {
        HStack(spacing: 6) {
            if isRecording {
                discardButton.transition(.opacity)
            }
            ZStack {
                StripWave(levels: model.levels, isOn: isRecording, isPaused: status.isPaused)
                    .frame(height: 58)
                    .opacity(status.advice == nil && !status.isPaused ? 1 : 0.25)
                middle
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            DictateButton(phase: isRecording ? .recording : status.phase, size: 42, action: toggle)
                .disabled(model.dictation.isStarting)
                .accessibilityValue(status.isStandingBy ? localized("standby_ios_active") : "")
        }
        .padding(.horizontal, Self.margin)
        .animation(.easeOut(duration: 0.18), value: isRecording)
        .animation(.easeOut(duration: 0.18), value: isChoosingStyle)
        .animation(.easeOut(duration: 0.18), value: result)
        .animation(.easeOut(duration: 0.18), value: status.restorableUntil)
        .animation(.easeOut(duration: 0.18), value: model.foreignOffer)
        .onChange(of: status.phase) { old, new in
            isErrorSeen = false
            isChoosingStyle = false
            isExplaining = false
            let shared = SharedState.group
            let hasCome = old == .transcribing && new == .idle && status.error == nil && !shared.pending.isWaiting()
            result = hasCome ? shared.lastNote : nil
        }
        .task(id: result) {
            guard result != nil else { return }
            try? await Task.sleep(for: .seconds(1.9))
            if !Task.isCancelled { result = nil }
        }
        .task(id: status.error) {
            guard status.error != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { isErrorSeen = true }
        }
    }

    @ViewBuilder private var middle: some View {
        if isRecording {
            message(status.isPaused ? localized("record_waiting") : status.advice?.message)
        } else if status.phase == .transcribing {
            message(localized("record_transcribing"))
        } else if isExplaining {
            message(localized("keyboard_ios_full_access"))
        } else if status.restorableUntil != nil {
            // Once the cross and the voice are out of the way.
            discarded.transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.15)))
        } else if let offer = model.foreignOffer, offer.step == .asking {
            foreignOfferRow(offer).transition(.opacity)
        } else if let error = status.error, !isErrorSeen {
            message(error.message)
        } else if let result {
            // It shows that the text has come.
            message(result).transition(.opacity)
        } else {
            chips.transition(.opacity)
        }
    }

    private func message(_ text: String?) -> some View {
        Text(text ?? "")
            .font(Theme.captionFont)
            .lineLimit(2)
            .minimumScaleFactor(0.75)
            .multilineTextAlignment(isRecording ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: isRecording ? .center : .leading)
            .padding(.horizontal, 6)
            .onChange(of: text, initial: true) {
                if let text { AccessibilityNotification.Announcement(text).post() }
            }
    }

    /// The way back is far from the cross, so a second tap there does nothing.
    private var discarded: some View {
        HStack(spacing: 8) {
            message(localized("record_discarded"))
            chip(localized("record_restore")) { controller?.restore() }
        }
    }

    /// One line and two buttons inside the existing strip height.
    private func foreignOfferRow(_ offer: ForeignOffer) -> some View {
        HStack(spacing: 6) {
            Text(offer.questionTitle)
                .font(Theme.captionFont)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onAppear { AccessibilityNotification.Announcement(offer.questionTitle).post() }
            Button {
                model.dismissForeignOffer()
            } label: {
                Text(localized("foreign_not_now"))
                    .font(Theme.captionFont)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 34)
            }
            .buttonStyle(PressedStyle())
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            chip(offer.addTitle, isOn: true) { controller?.acceptForeignOffer() }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if isChoosingStyle {
                    ForEach(TextStyle.allCases, id: \.self) { style in
                        chip(style.title, isOn: style == model.settings.value.style) {
                            model.settings.update { $0.with(\.style, style) }
                            isChoosingStyle = false
                        }
                    }
                } else {
                    // Without full access the keyboard cannot save a choice.
                    if model.hasFullAccess {
                        if let language = model.languageName {
                            chip(language) { model.switchLanguage() }
                                .accessibilityLabel(localized("languages_dictate_in"))
                                .accessibilityValue(model.languageDescription)
                        }
                        chip(model.settings.value.style.title) { isChoosingStyle = true }
                            .accessibilityLabel(localized("keyboard_style"))
                            .accessibilityValue(model.settings.value.style.title)
                    }
                    if model.hasNote || model.hasPendingText {
                        chip(localized("keyboard_paste"), isOn: model.hasPendingText) {
                            controller?.pasteLastNote()
                        }
                        .accessibilityLabel(localized("keyboard_paste_last"))
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .modifier(SharpEdges())
    }

    private func chip(_ title: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.captionFont)
                .lineLimit(1)
                .foregroundStyle(isOn ? Theme.background : Theme.text)
                .padding(.horizontal, 13)
                .frame(minWidth: 44, minHeight: 34)
                .background(isOn ? Theme.text : Theme.fill, in: .capsule)
                .frame(maxHeight: .infinity)
        }
        .buttonStyle(PressedStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var discardButton: some View {
        Button {
            controller?.discard()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 40, height: 44)
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel(localized("record_discard"))
    }

    private func toggle() {
        model.dismissForeignOffer()
        if model.hasFullAccess {
            controller?.toggleDictation()
        } else {
            isExplaining = true
        }
    }
}
