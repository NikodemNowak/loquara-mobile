import ActivityKit
import SwiftUI
import WidgetKit

struct LoquaraLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LoquaraActivityAttributes.self) { context in
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(context.state.isRecording ? LoquaraColors.recordingSoft : LoquaraColors.successSoft)
                        .frame(width: 40, height: 40)
                    LoquaraMark(
                        color: context.state.isRecording ? LoquaraColors.recording : LoquaraColors.success,
                        size: 18
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Loquara")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LoquaraColors.text)
                        if context.state.isRecording {
                            HStack(spacing: 4) {
                                Text("REC")
                                Text(context.attributes.startedAt, style: .timer)
                                    .monospacedDigit()
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(LoquaraColors.recording)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(LoquaraColors.recordingSoft)
                            )
                        } else {
                            Text("OK")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(LoquaraColors.success)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(LoquaraColors.successSoft)
                                )
                        }
                    }
                    Text(context.state.previewText.isEmpty ? context.state.statusText : context.state.previewText)
                        .font(.caption)
                        .foregroundStyle(LoquaraColors.muted)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)
            }
            .padding(14)
            .widgetURL(context.state.isRecording ? LoquaraShared.urlSchemeStop : LoquaraShared.urlSchemeOpen)
            .activityBackgroundTint(LoquaraColors.bg)
            .activitySystemActionForegroundColor(LoquaraColors.text)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(context.state.isRecording ? LoquaraColors.recording : LoquaraColors.success)
                            .frame(width: 8, height: 8)
                        Text("Loquara")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LoquaraColors.text)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.isRecording {
                        Text(context.attributes.startedAt, style: .timer)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(LoquaraColors.recording)
                    } else {
                        Text("OK")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(LoquaraColors.success)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.statusText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(LoquaraColors.text)
                        if !context.state.previewText.isEmpty {
                            Text(context.state.previewText)
                                .font(.caption)
                                .foregroundStyle(LoquaraColors.muted)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
                }
            } compactLeading: {
                LoquaraMark(
                    color: context.state.isRecording ? LoquaraColors.recording : LoquaraColors.success,
                    size: 13
                )
            } compactTrailing: {
                if context.state.isRecording {
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(LoquaraColors.recording)
                        .frame(maxWidth: 42)
                } else {
                    Text("OK")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(LoquaraColors.success)
                }
            } minimal: {
                Circle()
                    .fill(context.state.isRecording ? LoquaraColors.recording : LoquaraColors.success)
                    .frame(width: 8, height: 8)
            }
            .widgetURL(context.state.isRecording ? LoquaraShared.urlSchemeStop : LoquaraShared.urlSchemeOpen)
            .keylineTint(context.state.isRecording ? LoquaraColors.recording : LoquaraColors.success)
        }
    }
}
