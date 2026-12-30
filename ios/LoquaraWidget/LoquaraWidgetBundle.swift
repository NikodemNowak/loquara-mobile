import SwiftUI
import WidgetKit

@main
struct LoquaraWidgetBundle: WidgetBundle {
    var body: some Widget {
        DictationLiveActivity()
        if #available(iOS 18.0, *) {
            DictationControl()
        }
    }
}
