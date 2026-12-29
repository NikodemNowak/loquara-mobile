import AppIntents
import SwiftUI
import WidgetKit

/// iOS 18 Control Center, Lock Screen & Action Button control.
@available(iOS 18.0, *)
struct LoquaraControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "io.loquara.mobile.recordcontrol") {
            ControlWidgetButton(action: WidgetToggleDictationIntent()) {
                Label("Loquara Dyktowanie", systemImage: "mic.fill")
            }
        }
        .displayName("Loquara")
        .description("Rozpocznij lub zatrzymaj dyktowanie offline (TinyASR).")
    }
}

@available(iOS 18.0, *)
struct WidgetToggleDictationIntent: AppIntent {
    static var title: LocalizedStringResource = "Loquara: Dyktowanie"
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        LoquaraShared.requestPendingControlToggle()
        return .result()
    }
}
