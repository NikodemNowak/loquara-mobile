import SwiftUI

/// The bottom of the screen: language, search and settings, or what a running dictation needs.
struct DictationBar: View {
    private static let buttonSize: CGFloat = 72
    private static let bottom: CGFloat = 24
    /// Above the safe area.
    static let buttonCentre = bottom + buttonSize / 2

    @Environment(AppModel.self) private var app
    @State private var isCopied = false

    let state: DictationState
    let isOn: Bool
    let isBusy: Bool
    let onSearch: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                if isBusy {
                    running.transition(.opacity)
                } else {
                    resting.transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity)
            DictateButton(phase: isOn ? .recording : state.phase, size: Self.buttonSize) { app.recording.toggle() }
        }
        .font(Theme.labelFont)
        .padding(.horizontal, Theme.margin)
        .padding(.bottom, Self.bottom)
        // The bar keeps one row, so very large text would not fit.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .task(id: state.lastNote?.id) {
            guard state.lastNote != nil, app.settings.value.copyNotes else {
                isCopied = false
                return
            }
            isCopied = true
            try? await Task.sleep(for: .seconds(2.6))
            if !Task.isCancelled { isCopied = false }
        }
    }

    private var resting: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .leading) {
                LanguageMenu().opacity(isCopied ? 0 : 1)
                if isCopied { Text(localized("record_copied")) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.2), value: isCopied)

            icon("notes_search", action: onSearch) {
                Image(systemName: "magnifyingglass").font(.system(size: 20))
            }
            icon("settings_title") {
                app.path.append(.settings)
            } label: {
                Sliders()
                    .stroke(Theme.text, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .frame(width: 23, height: 18)
            }
        }
        .padding(.trailing, 26)
    }

    private var running: some View {
        ZStack {
            if state.phase != .transcribing {
                Button {
                    app.recording.discard()
                } label: {
                    Text(localized("record_discard"))
                        .padding(.trailing, 20)
                        .frame(minWidth: Theme.minimumTarget, minHeight: Theme.minimumTarget, alignment: .leading)
                }
                .buttonStyle(PressedStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Group {
                if state.phase == .transcribing {
                    Text(localized("record_transcribing"))
                } else if let startedAt = state.startedAt {
                    Text(startedAt, style: .timer).monospacedDigit()
                }
            }
            // In the middle of the screen, and not only of what the button leaves.
            .offset(x: Self.buttonSize / 2)
            .allowsHitTesting(false)
        }
    }

    private func icon(
        _ title: String,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> some View
    ) -> some View {
        Button(action: action) {
            label().frame(width: Theme.minimumTarget, height: Theme.minimumTarget)
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel(localized(title))
    }
}

/// Two sliders, for the settings.
private struct Sliders: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.height * 0.19
        var path = Path()
        for (knob, y) in [(0.64, rect.minY + radius), (0.36, rect.maxY - radius)] {
            let centre = rect.minX + rect.width * knob
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: centre - radius, y: y))
            path.addEllipse(in: CGRect(x: centre - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
            path.move(to: CGPoint(x: centre + radius, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        return path
    }
}
