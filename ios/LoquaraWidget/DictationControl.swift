import SwiftUI
import WidgetKit

/// For Control Center, the Lock Screen and the Action Button.
@available(iOS 18.0, *)
struct DictationControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "io.loquara.mobile.recordcontrol") {
            ControlWidgetButton(action: ToggleDictationIntent()) {
                Label(localized("record_start"), image: "loquara")
            }
        }
        .displayName("Loquara")
        .description("intent_ios_dictate_body")
    }
}
