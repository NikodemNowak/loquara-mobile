import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// A dictation on the Lock Screen and in the Dynamic Island: whether Loquara hears you, for how long, and the
/// buttons.
struct DictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivity.self) { context in
            LockScreenView(state: context.state)
                .activityBackgroundTint(Theme.background)
                .activitySystemActionForegroundColor(Theme.text)
                .widgetURL(AppURL.open)
                // Light needs a dark ground.
                .environment(\.colorScheme, .dark)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading, priority: 1) {
                    Headline(state: context.state, isNarrow: true).frame(height: 28).padding(.leading, 18)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Clock(state: context.state).font(Theme.headlineFont).frame(height: 28).padding(.trailing, 18)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Details(state: context.state, buttonHeight: 42, margin: 14).padding(.top, 6)
                }
            } compactLeading: {
                Spark(state: context.state).padding(.leading, 4)
            } compactTrailing: {
                CompactStage(state: context.state).padding(.trailing, 4)
            } minimal: {
                Spark(state: context.state)
            }
            .contentMargins(.horizontal, 0, for: .expanded)
            .keylineTint(.white)
            .widgetURL(AppURL.open)
        }
    }
}

private struct LockScreenView: View {
    let state: DictationActivity.ContentState

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Headline(state: state)
                Spacer(minLength: 8)
                Clock(state: state).font(Theme.headlineFont)
            }
            .frame(minHeight: 26)
            .padding(.horizontal, 20)
            Details(state: state, buttonHeight: 44, margin: 14)
        }
        .foregroundStyle(Theme.text)
        .padding(.vertical, 16)
        // The card may be no taller than 160 points.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// What is going on, in one or two words.
private struct Headline: View {
    let state: DictationActivity.ContentState
    /// The island has room for one word, and its light already shows that Loquara hears you.
    var isNarrow = false

    var body: some View {
        HStack(spacing: 10) {
            Mark().fill(VoiceLight.colours).frame(width: 24, height: 24).accessibilityHidden(true)
            Text(title).font(Theme.labelFont).lineLimit(1).minimumScaleFactor(0.75)
        }
    }

    private var title: String {
        if state.standsByUntil != nil { return state.title }
        return switch state.stage {
        case .recording where state.isPaused: localized("record_ios_paused")
        case .recording: localized(state.isHeard && !isNarrow ? "record_ios_heard" : "record_listening")
        case .transcribing: state.title
        case .done: localized(Self.copiesNotes ? "record_copied" : "record_finish")
        case .failed, .discarded: "Loquara"
        }
    }

    private static var copiesNotes: Bool {
        let file = try? Data(contentsOf: SettingsStore.groupFile)
        let settings = file.flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        return settings?.copyNotes ?? true
    }
}

/// The light and the buttons, then the words or what went wrong.
private struct Details: View {
    let state: DictationActivity.ContentState
    let buttonHeight: CGFloat
    let margin: CGFloat

    var body: some View {
        VStack(spacing: 14) {
            switch state.stage {
            case .recording:
                VoiceLight(isHeard: state.isHeard && !state.isPaused).padding(.horizontal, 20)
                HStack(spacing: 10) {
                    Button(localized("record_discard"), intent: DiscardDictationIntent())
                        .buttonStyle(ActionStyle(isMain: false, height: buttonHeight))
                    Button(localized("record_finish"), intent: FinishDictationIntent())
                        .buttonStyle(ActionStyle(isMain: true, height: buttonHeight))
                }
                .padding(.horizontal, margin)
            case .transcribing:
                VoiceLight(isHeard: false).padding(.horizontal, 20)
            case .done, .failed, .discarded:
                HStack(spacing: 12) {
                    Text(state.text)
                        .font(Theme.bodyFont)
                        .lineLimit(3)
                        .privacySensitive(state.stage == .done)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if state.stage == .discarded {
                        // Not where the button to discard was, so that a second tap there does nothing.
                        Button(localized("record_restore"), intent: RestoreDictationIntent())
                            .buttonStyle(ActionStyle(isMain: true, height: buttonHeight))
                            .frame(width: 132)
                    } else if state.standsByUntil != nil {
                        Button(localized("standby_ios_end"), intent: EndStandbyIntent())
                            .buttonStyle(ActionStyle(isMain: false, height: buttonHeight))
                            .frame(width: 84)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

private struct ActionStyle: ButtonStyle {
    let isMain: Bool
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.labelFont)
            .foregroundStyle(isMain ? Theme.background : Theme.text)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(isMain ? Theme.text : Theme.fill, in: .capsule)
    }
}

private struct Clock: View {
    let state: DictationActivity.ContentState
    var width: CGFloat = 64

    var body: some View {
        if state.stage == .recording, !state.isPaused {
            Text(state.startedAt, style: .timer)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // A timer otherwise takes all the width it can get.
                .frame(width: width, alignment: .trailing)
        }
    }
}

/// The logo where there is hardly any room, lit while Loquara hears somebody.
private struct Spark: View {
    let state: DictationActivity.ContentState

    var body: some View {
        Mark()
            .fill(VoiceLight.colours)
            .frame(width: 21, height: 21)
            .opacity(state.stage == .recording && !state.isHeard ? 0.55 : 1)
            .animation(.easeOut(duration: 0.4), value: state.isHeard)
            .accessibilityElement()
            .accessibilityLabel(state.title)
    }
}

private struct CompactStage: View {
    let state: DictationActivity.ContentState

    var body: some View {
        switch state.stage {
        case .recording where state.isPaused: Image(systemName: "pause.fill")
        case .recording: Clock(state: state, width: 44).font(.system(size: 14, weight: .semibold))
        case .transcribing: Image(systemName: "ellipsis")
        case .done: Image(systemName: "checkmark").accessibilityLabel(localized("record_finish"))
        case .failed: Image(systemName: "exclamationmark")
        case .discarded: Image(systemName: "xmark")
        }
    }
}
