import SwiftUI

@main
struct LoquaraApp: App {
    @StateObject private var controller = RecordingController.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(controller)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    if url.scheme == "loquara" {
                        controller.toggle()
                    }
                }
        }
    }
}
