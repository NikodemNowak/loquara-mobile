import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// A dictation on the Lock Screen and in the Dynamic Island: whether Loquara hears you, for how long, and the
/// buttons.
struct DictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivity.self) { context in
            LockScreenView(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(Theme.background)
                .activitySystemActionForegroundColor(Theme.text)
                .widgetURL(AppURL.open)
                // Light needs a dark ground.
                .environment(\.colorScheme, .dark)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading, priority: 1) {
                    Headline(state: context.state, isStale: context.isStale, isNarrow: true)
                        .frame(height: 28)
                        .padding(.leading, 18)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TrailingInfo(state: context.state, isStale: context.isStale)
                        .font(Theme.headlineFont)
                        .frame(height: 28)
                        .padding(.trailing, 18)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Details(state: context.state, isStale: context.isStale, buttonHeight: 42, margin: 14)
                        .padding(.top, 6)
                }
            } compactLeading: {
                Spark(state: context.state).padding(.leading, 4)
            } compactTrailing: {
                CompactStage(state: context.state, isStale: context.isStale).padding(.trailing, 4)
            } minimal: {
                Spark(state: context.state)
            }
            .contentMargins(.horizontal, 0, for: .expanded)
            .keylineTint(.white)
            .widgetURL(AppURL.open)
        }
    }
}

extension DictationActivity.ContentState {
    /// Never show a frozen progress bar once the system marks the update stale.
    fileprivate func effectiveStage(isStale: Bool) -> DictationActivity.Stage {
        if stage == .foreignDownloading, isStale { return .foreignResume }
        return stage
    }
}

private struct LockScreenView: View {
    let state: DictationActivity.ContentState
    let isStale: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Headline(state: state, isStale: isStale)
                Spacer(minLength: 8)
                TrailingInfo(state: state, isStale: isStale).font(Theme.headlineFont)
            }
            .frame(minHeight: 26)
            .padding(.horizontal, 20)
            Details(state: state, isStale: isStale, buttonHeight: 40, margin: 14)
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
    var isStale = false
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
        return switch state.effectiveStage(isStale: isStale) {
        case .recording where state.isPaused: localized("record_paused")
        case .recording: localized(state.isHeard && !isNarrow ? "record_ios_heard" : "record_listening")
        case .transcribing: state.title
        case .done: localized(state.isCopied ? "record_copied" : "record_finish")
        case .failed, .discarded, .foreignAsk, .foreignDownloading, .foreignResume, .foreignReading,
            .foreignDone, .foreignFailed:
            "Loquara"
        }
    }
}

private struct TrailingInfo: View {
    let state: DictationActivity.ContentState
    let isStale: Bool

    var body: some View {
        switch state.effectiveStage(isStale: isStale) {
        case .recording where !state.isPaused:
            Clock(state: state)
        case .foreignDownloading:
            Text("\(Int((state.progress * 100).rounded()))%")
                .monospacedDigit()
                .font(Theme.labelFont)
                .foregroundStyle(Theme.secondaryText)
        default:
            EmptyView()
        }
    }
}

/// The light and the buttons, then the words or what went wrong.
private struct Details: View {
    let state: DictationActivity.ContentState
    let isStale: Bool
    let buttonHeight: CGFloat
    let margin: CGFloat

    var body: some View {
        VStack(spacing: 12) {
            switch state.effectiveStage(isStale: isStale) {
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
            case .foreignAsk:
                VStack(spacing: 10) {
                    Text(state.text)
                        .font(Theme.bodyFont)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                    HStack(spacing: 10) {
                        Button(intent: DeclineForeignLanguageIntent()) {
                            Text(localized("foreign_not_now"))
                        }
                        .buttonStyle(ActionStyle(isMain: false, height: buttonHeight))
                        Button(intent: AddForeignLanguageIntent()) {
                            Text(state.addLabel)
                        }
                        .buttonStyle(ActionStyle(isMain: true, height: buttonHeight))
                    }
                    .padding(.horizontal, margin)
                }
            case .foreignDownloading:
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(state.text)
                            .font(Theme.bodyFont)
                            .lineLimit(1)
                        Capsule()
                            .fill(Theme.fill)
                            .frame(height: 3)
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(Theme.text)
                                    .scaleEffect(x: max(0.02, min(1, state.progress)), anchor: .leading)
                            }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(localized("common_cancel"), intent: DeclineForeignLanguageIntent())
                        .buttonStyle(ActionStyle(isMain: false, height: buttonHeight))
                        .frame(width: 96)
                }
                .padding(.horizontal, 20)
            case .foreignResume:
                Text(localized("foreign_resume"))
                    .font(Theme.bodyFont)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
            case .foreignReading:
                Text(state.text)
                    .font(Theme.bodyFont)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                VoiceLight(isHeard: false).padding(.horizontal, 20)
            case .foreignDone:
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(localized(state.isCopied ? "notes_copied" : "foreign_done"))
                            .font(Theme.captionFont)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                        Text(state.text)
                            .font(Theme.bodyFont)
                            .lineLimit(2)
                            .privacySensitive()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(intent: CopyForeignTextIntent()) {
                        Text(localized(state.isCopied ? "notes_copied" : "common_copy"))
                    }
                    .buttonStyle(ActionStyle(isMain: !state.isCopied, height: buttonHeight))
                    .frame(width: 112)
                }
                .padding(.horizontal, 20)
            case .foreignFailed:
                Text(state.text)
                    .font(Theme.captionFont)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                HStack(spacing: 10) {
                    Button(localized("common_close"), intent: DeclineForeignLanguageIntent())
                        .buttonStyle(ActionStyle(isMain: false, height: buttonHeight))
                    Button(localized("common_try_again"), intent: AddForeignLanguageIntent())
                        .buttonStyle(ActionStyle(isMain: true, height: buttonHeight))
                }
                .padding(.horizontal, margin)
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
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(isMain ? Theme.background : Theme.text)
            .padding(.horizontal, 8)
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
    var isStale = false

    var body: some View {
        switch state.effectiveStage(isStale: isStale) {
        case .recording where state.isPaused: Image(systemName: "pause.fill")
        case .recording: Clock(state: state, width: 44).font(.system(size: 14, weight: .semibold))
        case .transcribing, .foreignReading: Image(systemName: "ellipsis")
        case .done, .foreignDone: Image(systemName: "checkmark").accessibilityLabel(localized("record_finish"))
        case .failed, .foreignFailed: Image(systemName: "exclamationmark")
        case .discarded: Image(systemName: "xmark")
        case .foreignAsk: Image(systemName: "plus.circle")
        case .foreignDownloading: Image(systemName: "arrow.down.circle")
        case .foreignResume: Image(systemName: "exclamationmark.circle")
        }
    }
}
