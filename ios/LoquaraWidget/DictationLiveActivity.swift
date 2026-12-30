import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// A dictation on the Lock Screen and in the Dynamic Island. The voice is the picture, words stay small.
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
                DynamicIslandExpandedRegion(.leading) {
                    Headline(state: context.state).frame(height: 28).padding(.leading, 18)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Clock(state: context.state).font(Theme.labelFont).frame(height: 28).padding(.trailing, 18)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Details(state: context.state, waveHeight: 46, buttonHeight: 38, margin: 14)
                }
            } compactLeading: {
                Spark(state: context.state).padding(.leading, 2)
            } compactTrailing: {
                CompactStage(state: context.state).padding(.trailing, 4)
            } minimal: {
                Spark(state: context.state, width: 24)
            }
            .contentMargins(.horizontal, 0, for: .expanded)
            .keylineTint(.white)
            .widgetURL(AppURL.open)
        }
    }
}

extension DictationActivity.ContentState {
    /// Nil once there is an outcome.
    fileprivate var motion: ActivityWave.Motion? {
        switch stage {
        case .recording: isPaused ? .flat : .speaking
        case .transcribing: .calm
        case .done, .failed: nil
        }
    }
}

private struct LockScreenView: View {
    let state: DictationActivity.ContentState

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Headline(state: state)
                Spacer(minLength: 8)
                Clock(state: state).font(Theme.labelFont)
            }
            .frame(minHeight: 22)
            .padding(.horizontal, 20)
            Details(state: state, waveHeight: 56, buttonHeight: 42, margin: 14)
        }
        .foregroundStyle(Theme.text)
        .padding(.vertical, 14)
        // The card may be no taller than 160 points.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// What is going on, in one or two words.
private struct Headline: View {
    let state: DictationActivity.ContentState

    var body: some View {
        HStack(spacing: 10) {
            if state.motion == nil { Logo(size: 26) }
            Text(title).font(Theme.labelFont).lineLimit(1).minimumScaleFactor(0.75)
        }
    }

    private var title: String {
        if state.standsByUntil != nil { return state.title }
        return switch state.stage {
        case .recording where state.isPaused: localized("record_ios_paused")
        case .recording, .transcribing: state.title
        case .done: localized(Self.copiesNotes ? "record_copied" : "record_finish")
        case .failed: "Loquara"
        }
    }

    private static var copiesNotes: Bool {
        let file = try? Data(contentsOf: SettingsStore.groupFile)
        let settings = file.flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        return settings?.copyNotes ?? true
    }
}

/// The voice and the buttons, then the words or what went wrong.
private struct Details: View {
    let state: DictationActivity.ContentState
    let waveHeight: CGFloat
    let buttonHeight: CGFloat
    let margin: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            if let motion = state.motion {
                // From edge to edge, like in the app.
                ActivityWave(size: .wave, motion: motion).frame(height: waveHeight)
            }
            switch state.stage {
            case .recording:
                HStack(spacing: 10) {
                    Button(localized("record_discard"), intent: DiscardDictationIntent())
                        .buttonStyle(ActionStyle(isMain: false, height: buttonHeight))
                    Button(localized("record_finish"), intent: FinishDictationIntent())
                        .buttonStyle(ActionStyle(isMain: true, height: buttonHeight))
                }
                .padding(.horizontal, margin)
            case .transcribing:
                EmptyView()
            case .done, .failed:
                HStack(spacing: 12) {
                    Text(state.text)
                        .font(Theme.bodyFont)
                        .lineLimit(3)
                        .privacySensitive(state.stage == .done)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if state.standsByUntil != nil {
                        Button(localized("standby_off"), intent: EndStandbyIntent())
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

private struct Logo: View {
    let size: CGFloat

    var body: some View {
        Image("logo")
            .resizable()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The voice where there is hardly any room, then the logo.
private struct Spark: View {
    let state: DictationActivity.ContentState
    var width: CGFloat = 36

    var body: some View {
        Group {
            if let motion = state.motion {
                ActivityWave(size: .spark, motion: motion).frame(width: width, height: width * 22 / 36)
            } else {
                Logo(size: 22)
            }
        }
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
        }
    }
}
