import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The system draws it again only when the stage changes, so nothing here moves but the clock.
struct DictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivity.self) { context in
            LockScreenView(context: context)
                .activityBackgroundTint(Theme.background)
                .activitySystemActionForegroundColor(Theme.text)
                .widgetURL(AppURL.open)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Mark().frame(width: 28, height: 28).padding(.leading, 6).accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Clock(context: context).font(Theme.headlineFont).frame(height: 28).padding(.trailing, 6)
                }
                // Beside the camera there is no room for words.
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Headline(state: context.state)
                        Details(state: context.state)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Mark().frame(width: 20, height: 20).padding(.leading, 4).accessibilityHidden(true)
            } compactTrailing: {
                CompactStage(context: context).padding(.trailing, 4)
            } minimal: {
                Mark().frame(width: 20, height: 20).accessibilityLabel(context.state.title)
            }
            .keylineTint(.white)
            .widgetURL(AppURL.open)
        }
    }
}

private struct LockScreenView: View {
    let context: ActivityViewContext<DictationActivity>

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Mark().frame(width: 34, height: 34).accessibilityHidden(true)
                Headline(state: context.state)
                Spacer(minLength: 0)
                Clock(context: context).font(Theme.headlineFont)
            }
            Details(state: context.state)
        }
        .foregroundStyle(Theme.text)
        .padding(18)
    }
}

/// What is going on, in one or two words.
private struct Headline: View {
    let state: DictationActivity.ContentState

    var body: some View {
        Text(title).font(Theme.headlineFont).lineLimit(1).minimumScaleFactor(0.8)
    }

    private var title: String {
        switch state.stage {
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

/// The buttons while recording, then the words or what went wrong.
private struct Details: View {
    let state: DictationActivity.ContentState

    var body: some View {
        switch state.stage {
        case .recording:
            HStack(spacing: 10) {
                Button(localized("record_discard"), intent: DiscardDictationIntent())
                    .buttonStyle(ActionStyle(isMain: false))
                Button(localized("record_finish"), intent: FinishDictationIntent())
                    .buttonStyle(ActionStyle(isMain: true))
            }
        case .transcribing:
            EmptyView()
        case .done, .failed:
            Text(state.text)
                .font(Theme.labelFont)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ActionStyle: ButtonStyle {
    let isMain: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.labelFont)
            .foregroundStyle(isMain ? Theme.background : Theme.text)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(isMain ? Theme.text : Theme.fill, in: .capsule)
    }
}

private struct Clock: View {
    let context: ActivityViewContext<DictationActivity>
    var width: CGFloat = 58

    var body: some View {
        if context.state.stage == .recording {
            Text(context.attributes.startedAt, style: .timer)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // A timer otherwise takes all the width it can get.
                .frame(width: width, alignment: .trailing)
        }
    }
}

private struct CompactStage: View {
    let context: ActivityViewContext<DictationActivity>

    var body: some View {
        switch context.state.stage {
        case .recording: Clock(context: context, width: 44).font(.system(size: 14, weight: .semibold))
        case .transcribing: Image(systemName: "ellipsis").accessibilityLabel(context.state.title)
        case .done: Image(systemName: "checkmark").accessibilityLabel(localized("record_finish"))
        case .failed: Image(systemName: "exclamationmark").accessibilityLabel(context.state.title)
        }
    }
}
