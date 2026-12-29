import SwiftUI

@main
struct LoquaraApp: App {
    @StateObject private var controller = RecordingController.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSplash = true
    @State private var markScale: CGFloat = 0.90
    @State private var wordmarkOpacity: Double = 0.0

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()
                    .environmentObject(controller)
                    .preferredColorScheme(.dark)

                if showSplash {
                    splashView
                        .transition(.opacity)
                        .zIndex(10)
                }
            }
            .onAppear {
                withAnimation(.spring(response: 0.48, dampingFraction: 0.82)) {
                    markScale = 1.0
                }
                withAnimation(.easeOut(duration: 0.34).delay(0.12)) {
                    wordmarkOpacity = 1.0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                    withAnimation(.easeInOut(duration: 0.28)) {
                        showSplash = false
                    }
                }
                if LoquaraShared.consumePendingControlToggle() {
                    controller.toggle()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, LoquaraShared.consumePendingControlToggle() {
                    controller.toggle()
                }
            }
            .onOpenURL { url in
                guard url.scheme == "loquara" else { return }
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let source = components?.queryItems?.first(where: { $0.name == "source" })?.value
                controller.handleDeepLink(fromKeyboard: source == "keyboard")
            }
        }
    }

    private var splashView: some View {
        ZStack {
            LoquaraColors.bg.ignoresSafeArea()

            VStack(spacing: 14) {
                LoquaraMark(size: 56)
                    .scaleEffect(markScale)

                Text("Loquara")
                    .font(.system(size: 24, weight: .medium))
                    .tracking(-0.6)
                    .foregroundStyle(LoquaraColors.text)
                    .opacity(wordmarkOpacity)
            }
        }
    }
}
