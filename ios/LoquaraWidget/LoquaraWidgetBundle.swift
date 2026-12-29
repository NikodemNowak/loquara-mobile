import SwiftUI
import WidgetKit

@main
struct LoquaraWidgetBundle: WidgetBundle {
    var body: some Widget {
        LoquaraLiveActivity()
        if #available(iOS 18.0, *) {
            LoquaraControlWidget()
        }
    }
}
