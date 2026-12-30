import SwiftUI

@main
struct LoquaraApp: App {
    @State private var app = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .onOpenURL { app.recording.open($0) }
        }
    }
}
