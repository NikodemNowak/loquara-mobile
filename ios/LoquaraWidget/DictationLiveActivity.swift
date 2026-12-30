import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct DictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivity.self) { context in
            VStack(alignment: .leading) {
                HStack {
                    StageIcon(stage: context.state.stage)
                    Text(context.state.title).font(Theme.headlineFont).lineLimit(2)
                    Spacer()
                    Timer(context: context)
                }
                Actions(stage: context.state.stage)
            }
            .padding()
            .widgetURL(AppURL.open)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { StageIcon(stage: context.state.stage) }
                DynamicIslandExpandedRegion(.trailing) { Timer(context: context) }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.title).font(Theme.headlineFont).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.bottom) { Actions(stage: context.state.stage) }
            } compactLeading: {
                StageIcon(stage: context.state.stage)
            } compactTrailing: {
                Timer(context: context)
            } minimal: {
                StageIcon(stage: context.state.stage)
            }
            .widgetURL(AppURL.open)
        }
    }
}

private struct StageIcon: View {
    let stage: DictationActivity.Stage

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch stage {
        case .recording: "mic.fill"
        case .transcribing: "ellipsis"
        case .done: "checkmark"
        case .failed: "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch stage {
        case .recording: Theme.recording
        case .transcribing, .done: Theme.accent
        case .failed: Theme.warning
        }
    }
}

private struct Timer: View {
    let context: ActivityViewContext<DictationActivity>

    var body: some View {
        if context.state.stage == .recording {
            Text(context.attributes.startedAt, style: .timer)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                // A timer text otherwise takes all the width it can get.
                .frame(maxWidth: 48)
        }
    }
}

private struct Actions: View {
    let stage: DictationActivity.Stage

    var body: some View {
        if stage == .recording {
            HStack {
                Button(localized("record_discard"), intent: DiscardDictationIntent())
                Button(localized("record_finish"), intent: FinishDictationIntent()).tint(Theme.recording)
            }
            .frame(maxWidth: .infinity)
        }
    }
}
