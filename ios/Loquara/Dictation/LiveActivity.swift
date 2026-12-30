import ActivityKit
import Foundation

/// Shows the dictation on the Lock Screen and in the Dynamic Island.
@MainActor
final class LiveActivity {
    private static let secondsToRead: TimeInterval = 3
    private static let previewLength = 80

    private var current: Activity<DictationActivity>?

    init() {
        // If iOS killed the app while it was recording, its activity would stay there.
        for stale in Activity<DictationActivity>.activities {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func start() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        current = try? Activity.request(
            attributes: DictationActivity(startedAt: .now),
            content: Self.content(.recording)
        )
    }

    func showTranscribing() async {
        await current?.update(Self.content(.transcribing))
    }

    func discard() {
        guard let ended = current else { return }
        current = nil
        Task { await ended.end(nil, dismissalPolicy: .immediate) }
    }

    /// Shows the outcome for a moment.
    func finish(_ state: DictationState) async {
        guard let ended = current else { return }
        current = nil
        let content =
            if let error = state.error {
                Self.content(.failed, error.message)
            } else {
                Self.content(.done, String((state.lastNote?.text ?? "").prefix(Self.previewLength)))
            }
        await ended.end(content, dismissalPolicy: .after(.now + Self.secondsToRead))
    }

    private static func content(
        _ stage: DictationActivity.Stage,
        _ text: String = ""
    ) -> ActivityContent<DictationActivity.ContentState> {
        ActivityContent(state: DictationActivity.ContentState(stage: stage, text: text), staleDate: nil)
    }
}
