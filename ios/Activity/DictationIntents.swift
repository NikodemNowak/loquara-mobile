import AppIntents
import Foundation

/// For the Action Button, Control Center, Lock Screen and Shortcuts. Dictates without opening the app: iOS
/// lets an `AudioRecordingIntent` use the microphone in the background while a Live Activity runs.
///
/// Compiled into the app and the widget extension, which offers it as a control. iOS performs it in the app.
@available(iOS 18, *)
struct ToggleDictationIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "intent_ios_dictate"
    static let description = IntentDescription("intent_ios_dictate_body")

    @available(iOS 26, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @available(iOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if LOQUARA_APP
            let dictation = AppModel.shared.recording
            guard await !dictation.toggleFromIntent() else { return .result() }
            // iOS refused the microphone, or something has to be explained or allowed first.
            SharedState.group.toggleRequest.leave()
            if #available(iOS 26, *) {
                try await continueInForeground(alwaysConfirm: false)
                dictation.takeRequest()
            } else {
                throw needsToContinueInForegroundError { dictation.takeRequest() }
            }
        #endif
        return .result()
    }
}

#if LOQUARA_APP
    @available(iOS, introduced: 18, deprecated: 26)
    extension ToggleDictationIntent: ForegroundContinuableIntent {}
#endif

/// The same for iOS 17, which starts the microphone only in an open app. `perform()` may run before the app
/// is active, so it only leaves a request.
@available(iOS, introduced: 17, obsoleted: 18)
struct OpenAndDictateIntent: AppIntent {
    static let title: LocalizedStringResource = "intent_ios_dictate"
    static let description = IntentDescription("intent_ios_dictate_body")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        SharedState.group.toggleRequest.leave()
        #if LOQUARA_APP
            AppModel.shared.recording.takeRequest()
        #endif
        return .result()
    }
}

/// Buttons of the Live Activity.
struct FinishDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "record_finish"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if LOQUARA_APP
            await AppModel.shared.recording.finish()?.value
        #endif
        return .result()
    }
}

struct DiscardDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "record_discard"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if LOQUARA_APP
            AppModel.shared.recording.discard()
        #endif
        return .result()
    }
}

/// Brings back what was just discarded.
struct RestoreDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "record_restore"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if LOQUARA_APP
            await AppModel.shared.recording.restore()?.value
        #endif
        return .result()
    }
}

/// Closes the microphone the app keeps open for the keyboard.
struct EndStandbyIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "standby_ios_off"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if LOQUARA_APP
            AppModel.shared.recording.endStandby()
        #endif
        return .result()
    }
}

/// Accepts adding a spoken language offered on the Live Activity.
struct AddForeignLanguageIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "foreign_add"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if LOQUARA_APP
            AppModel.shared.recording.acceptOfferFromIntent()
        #endif
        return .result()
    }
}

/// Declines adding a spoken language or cancels its download.
struct DeclineForeignLanguageIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "foreign_not_now"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if LOQUARA_APP
            AppModel.shared.recording.declineOffer()
        #endif
        return .result()
    }
}

/// Copies the re-transcribed text from the Live Activity.
struct CopyForeignTextIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "common_copy"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if LOQUARA_APP
            AppModel.shared.recording.copyOffer()
        #endif
        return .result()
    }
}
