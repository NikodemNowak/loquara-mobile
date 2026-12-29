import AppIntents
import Foundation

/// Action Button / Control Center / Lock Screen / Shortcuts intent.
///
/// Compiled into both the app and the widget extension: iOS only honours
/// `openAppWhenRun` for a control when the app contains the same intent.
///
/// `perform()` may run while the app is still `.inactive`, where
/// `AVAudioSession.setActive(true)` fails with a `com.apple.coreaudio.avfaudio`
/// error. So it only leaves a request; the app starts the microphone once active.
public struct ToggleDictationIntent: AppIntent {
    public static var title: LocalizedStringResource = "Loquara: Dyktowanie"
    public static var description = IntentDescription("Rozpoczyna lub kończy dyktowanie offline (TinyASR).")
    public static var openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        LoquaraShared.requestPendingToggle()
        NotificationCenter.default.post(name: LoquaraShared.toggleRequested, object: nil)
        return .result()
    }
}
