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
                    // A language offer has one title, in the region below.
                    if !context.state.isForeign {
                        Headline(state: context.state, isNarrow: true)
                            .frame(height: 28)
                            .padding(.leading, 18)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.state.isForeign {
                        TrailingInfo(state: context.state)
                            .font(Theme.headlineFont)
                            .frame(height: 28)
                            .padding(.trailing, 18)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Details(state: context.state, isStale: context.isStale)
                        .padding(.top, context.state.isForeign ? 2 : 10)
                        .padding(.bottom, 4)
                }
            } compactLeading: {
                Spark(state: context.state, isStale: context.isStale).padding(.leading, 4)
            } compactTrailing: {
                CompactStage(state: context.state, isStale: context.isStale).padding(.trailing, 4)
            } minimal: {
                Spark(state: context.state, isStale: context.isStale)
            }
            .contentMargins(.horizontal, 0, for: .expanded)
            .keylineTint(.white)
            .widgetURL(AppURL.open)
        }
    }
}

extension DictationActivity.ContentState {
    fileprivate var isForeign: Bool {
        switch stage {
        case .recording, .transcribing, .done, .failed, .discarded: false
        case .foreignAsk, .foreignDownloading, .foreignOffline, .foreignResume, .foreignReading, .foreignDone,
            .foreignFailed:
            true
        }
    }

    /// Never show a frozen progress bar once the system marks the update stale.
    fileprivate func effectiveStage(isStale: Bool) -> DictationActivity.Stage {
        if stage == .foreignDownloading || stage == .foreignReading, isStale { return .foreignResume }
        return stage
    }
}

private struct LockScreenView: View {
    let state: DictationActivity.ContentState
    let isStale: Bool

    var body: some View {
        VStack(spacing: 14) {
            if !state.isForeign {
                HStack {
                    Headline(state: state)
                    Spacer(minLength: 8)
                    TrailingInfo(state: state).font(Theme.headlineFont)
                }
                .frame(minHeight: 26)
                .padding(.horizontal, 16)
            }
            Details(state: state, isStale: isStale)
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
            Text(title).font(Theme.cardTitleFont).lineLimit(1).minimumScaleFactor(0.75)
        }
    }

    private var title: String {
        if state.standsByUntil != nil { return state.title }
        return switch state.stage {
        case .recording where state.isPaused: localized("record_paused", in: state.language)
        case .recording:
            localized(state.isHeard && !isNarrow ? "record_ios_heard" : "record_listening", in: state.language)
        case .transcribing: state.title
        case .done: localized(state.isCopied ? "record_copied" : "record_finish", in: state.language)
        default: "Loquara"
        }
    }
}

private struct TrailingInfo: View {
    let state: DictationActivity.ContentState

    var body: some View {
        if state.stage == .recording, !state.isPaused { Clock(state: state) }
    }
}

/// The light and the buttons, the words or what went wrong, or the language offer.
private struct Details: View {
    private static let height: CGFloat = 42
    private static let quiet = Color(red: 0x2a / 255, green: 0x2d / 255, blue: 0x2f / 255)

    let state: DictationActivity.ContentState
    let isStale: Bool

    var body: some View {
        VStack(spacing: 14) {
            switch state.effectiveStage(isStale: isStale) {
            case .recording:
                VoiceLight(isHeard: state.isHeard && !state.isPaused).padding(.horizontal, 20)
                ButtonShares(shares: [1, 1]) {
                    button("record_discard", DiscardDictationIntent())
                    button("record_finish", FinishDictationIntent(), isMain: true)
                }
            case .transcribing:
                VoiceLight(isHeard: false).padding(.horizontal, 20)
            case .foreignAsk:
                offer()
                ButtonShares {
                    button("foreign_no", DeclineForeignLanguageIntent())
                    button("foreign_yes", AddForeignLanguageIntent(), isMain: true)
                }
            case .foreignDownloading, .foreignOffline:
                offer { pill("common_cancel", DeclineForeignLanguageIntent()) }
            case .foreignResume:
                offer(title: localized("foreign_resume", in: state.language), detail: "")
            case .foreignReading:
                offer()
            case .foreignDone:
                offer { pill(state.isCopied ? "notes_copied" : "common_copy", CopyForeignTextIntent(), isMain: true) }
            case .foreignFailed:
                offer()
                ButtonShares {
                    button("common_close", DeclineForeignLanguageIntent())
                    button("common_try_again", AddForeignLanguageIntent(), isMain: true)
                }
            case .done, .failed, .discarded:
                HStack(spacing: 12) {
                    Text(state.text)
                        .font(Theme.bodyFont)
                        .lineLimit(3)
                        .privacySensitive(state.stage == .done)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if state.stage == .discarded {
                        // Not where the button to discard was, so that a second tap there does nothing.
                        pill("record_restore", RestoreDictationIntent(), isMain: true)
                    } else if state.standsByUntil != nil {
                        pill("standby_ios_end", EndStandbyIntent())
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .padding(.horizontal, 16)
    }

    /// The globe, what it says, and sometimes one button beside them.
    private func offer(
        title: String? = nil,
        detail: String? = nil,
        @ViewBuilder action: () -> some View = { EmptyView() }
    ) -> some View {
        let stage = state.effectiveStage(isStale: isStale)
        let detail = detail ?? state.detail
        return HStack(spacing: 14) {
            globe(stage)
            VStack(alignment: .leading, spacing: 2) {
                Text(title ?? state.text)
                    .font(Theme.cardTitleFont)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .privacySensitive(stage == .foreignDone)
                if !detail.isEmpty {
                    Text(detail)
                        .font(Theme.cardDetailFont)
                        .monospacedDigit()
                        .foregroundStyle(Theme.grey)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            action()
        }
    }

    @ViewBuilder private func globe(_ stage: DictationActivity.Stage) -> some View {
        Group {
            switch stage {
            case .foreignDownloading: Globe(size: 46, progress: state.progress)
            case .foreignOffline, .foreignResume: Globe(size: 46, progress: state.progress, isDim: true)
            case .foreignFailed: Globe(size: 46, isDim: true)
            // A Live Activity cannot move, so another pose of the wave tells that it is read again.
            case .foreignReading: Globe(size: 46, phase: 2.4)
            default: Globe(size: 46)
            }
        }
        .accessibilityHidden(true)
    }

    // The label is a view of its own: with a plain title the language question never appeared at all.
    private func button(_ key: String, _ intent: some LiveActivityIntent, isMain: Bool = false) -> some View {
        Button(intent: intent) { Text(localized(key, in: state.language)) }
            .buttonStyle(PillStyle(isMain: isMain, height: Self.height, fill: Self.quiet, isWide: true))
    }

    /// As wide as its word.
    private func pill(_ key: String, _ intent: some LiveActivityIntent, isMain: Bool = false) -> some View {
        Button(intent: intent) { Text(localized(key, in: state.language)) }
            .buttonStyle(PillStyle(isMain: isMain, height: Self.height, fill: Self.quiet))
            .fixedSize()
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

/// The logo, or the globe of a language offer, where there is hardly any room.
private struct Spark: View {
    let state: DictationActivity.ContentState
    let isStale: Bool

    var body: some View {
        Group {
            if state.isForeign {
                switch state.effectiveStage(isStale: isStale) {
                case .foreignDownloading: Globe(size: 22, progress: state.progress)
                case .foreignOffline, .foreignResume, .foreignFailed: Globe(size: 22, isDim: true)
                default: Globe(size: 22)
                }
            } else {
                Mark()
                    .fill(VoiceLight.colours)
                    .frame(width: 21, height: 21)
                    .opacity(state.stage == .recording && !state.isHeard ? 0.55 : 1)
                    .animation(.easeOut(duration: 0.4), value: state.isHeard)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(state.title)
    }
}

private struct CompactStage: View {
    let state: DictationActivity.ContentState
    let isStale: Bool

    var body: some View {
        switch state.effectiveStage(isStale: isStale) {
        case .recording where state.isPaused: Glyph(.pause, size: 18)
        case .recording: Clock(state: state, width: 44).font(.system(size: 14, weight: .semibold))
        case .transcribing, .foreignReading: Glyph(.more, size: 18)
        case .done, .foreignDone:
            Glyph(.done, size: 18).accessibilityLabel(localized("record_finish", in: state.language))
        case .failed, .foreignFailed, .foreignOffline, .foreignResume: Glyph(.alert, size: 18)
        case .discarded: Glyph(.close, size: 18)
        case .foreignAsk: Text("\(state.code.uppercased())?").font(.system(size: 14, weight: .semibold))
        case .foreignDownloading:
            Text(localized("foreign_percent", String(Int((state.progress * 100).rounded())), in: state.language))
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
        }
    }
}
