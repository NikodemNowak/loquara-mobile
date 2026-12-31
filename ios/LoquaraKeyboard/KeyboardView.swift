import OSLog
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
                    onType: { isExplaining = false }
                )
                .frame(height: max(0, area.size.height - metrics.strip - metrics.bottom))
            }
        }
        // TEMPORARY
        .overlay { WaveTrial(recording: model.status.id).allowsHitTesting(false) }
        .foregroundStyle(Theme.text)
        // Some fields ask for a dark keyboard in a light app.
        .environment(\.colorScheme, isDark ? .dark : systemScheme)
        // Keys have a fixed height, so very large text would not fit.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .onAppear {
            isDark = controller?.textDocumentProxy.keyboardAppearance == .dark
            if model.hasFullAccess { KeyboardAccess.leaveWord() }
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
                LiveWave(
                    levels: model.levels,
                    isOn: isRecording,
                    isPaused: status.isPaused,
                    size: .strip
                )
                .frame(height: 58)
                .opacity(status.advice == nil && !status.isPaused ? 1 : 0.25)
                middle
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            DictateButton(phase: isRecording ? .recording : status.phase, size: 42, action: toggle)
                .disabled(model.dictation.isStarting)
                .accessibilityValue(status.isStandingBy ? localized("standby_active") : "")
        }
        .padding(.horizontal, Self.margin)
        .animation(.easeOut(duration: 0.18), value: isRecording)
        .animation(.easeOut(duration: 0.18), value: isChoosingStyle)
        .onChange(of: status.phase) { old, new in
            isErrorSeen = false
            isChoosingStyle = false
            isExplaining = false
            result = old == .transcribing && new == .idle && status.error == nil ? SharedState.group.lastNote : nil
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
            message(status.isPaused ? localized("record_paused") : status.advice?.message)
        } else if status.phase == .transcribing {
            message(localized("record_transcribing"))
        } else if isExplaining {
            message(localized("keyboard_ios_full_access"))
        } else if let error = status.error, !isErrorSeen {
            message(error.message)
        } else if let result {
            GeometryReader { area in
                let font = Theme.scaled("Medium", 16, .callout, maximum: 20)
                // Only the first row fits, and it shows that the text has come.
                SpectrumText(
                    phrases: [result],
                    font: font,
                    width: area.size.width - 8,
                    maximumRows: 1,
                    arrivesAtOnce: true
                )
                .padding(.leading, 6)
                .frame(maxHeight: .infinity)
            }
            .transition(.opacity)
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
                            .accessibilityLabel(localized("keyboard_ios_style"))
                            .accessibilityValue(model.settings.value.style.title)
                    }
                    if model.hasNote || model.hasPendingText {
                        chip(localized("keyboard_ios_paste"), isOn: model.hasPendingText) {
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
        if model.hasFullAccess {
            controller?.toggleDictation()
        } else {
            isExplaining = true
        }
    }
}

// TEMPORARY
private struct WaveTrial: View {
    @State private var clock = FrameClock()
    let recording: UUID?

    var body: some View {
        VStack(spacing: 0) {
            // 1 and 2: as it is, and made anew for each recording.
            HStack(spacing: 0) { wave; wave.id(recording) }
            // 3 and 4: no shader, moved by SwiftUI and by our clock.
            TimelineView(.animation) { frame in bar(frame.date.timeIntervalSinceReferenceDate) }
            bar(clock.now)
            // 5: the shader with the time of SwiftUI.
            TimelineView(.animation) { frame in
                Rectangle()
                    .colorEffect(
                        ShaderLibrary.liveWave(
                            .boundingRect, .float(frame.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100)),
                            .float(1), .float3(25, 1.7, 34), .float2(0.4, 180), .float(3), .color(.white),
                            .floatArray([Float](repeating: 0.6, count: 40))
                        )
                    )
                    .frame(height: 58)
            }
        }
        .task(id: recording) { await clock.run() }
        .task {
            while !Task.isCancelled {
                Logger.loquara.notice("CLOCK \(clock.now), real \(CACurrentMediaTime())")
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var wave: some View {
        LiveWave(levels: [0.6], isOn: true, size: .strip).frame(height: 58)
    }

    private func bar(_ time: Double) -> some View {
        Color.red.frame(width: 30, height: 12).offset(x: 150 * sin(time * 2))
    }
}
