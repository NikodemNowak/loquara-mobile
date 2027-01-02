import SwiftUI
import XCTest

@MainActor
final class DiscardLook: XCTestCase {
    func testKeyboard() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        for style in [UIUserInterfaceStyle.dark, .light] {
            let name = style == .dark ? "dark" : "light"
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let shared = SharedState(defaults: UserDefaults(suiteName: UUID().uuidString)!)
            shared.lastNote = "x"
            shared.languages = ["pl", "en"].map { Language(code: $0, tag: $0, pack: "pl") }
            let settings = SettingsStore(file: folder.appending(path: "settings.json"))
            settings.update { $0.with(\.languages, ["pl", "en"]) }
            let microphone = FakeMicrophone()
            let dictation = KeyboardDictation(
                core: FakeCore(),
                microphone: microphone,
                settings: settings,
                shared: shared,
                inbox: NoteInbox(folder: folder.appending(path: "inbox")),
                recordings: RecordingFolder(url: folder.appending(path: "recordings")),
                recognition: RecognitionGuard(defaults: shared.defaults, availableMemory: { nil }),
                copy: { _ in }
            )
            let signal = LiveSignal(file: folder.appending(path: "signal"))
            let model = KeyboardModel(settings: settings, dictation: dictation, shared: shared, signal: signal)
            model.hasFullAccess = true
            model.needsGlobe = false
            let window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = style
            let height = KeyboardMetrics(window.traitCollection).height
            let panel = style == .dark ? UIColor(white: 0.12, alpha: 1) : UIColor(white: 0.85, alpha: 1)
            window.rootViewController = UIHostingController(
                rootView: VStack(spacing: 0) {
                    Color(uiColor: style == .dark ? .black : .white)
                    KeyboardView(model: model, controller: nil)
                        .frame(height: height)
                        .padding(.bottom, 60)
                        .background(Color(uiColor: panel))
                }
                .ignoresSafeArea()
            )
            window.makeKeyAndVisible()
            try await Task.sleep(for: .seconds(1))
            XCTAssertTrue(dictation.start())
            microphone.onEvent(.started)
            for step in 0..<190 {
                let time = Double(step) * 0.033
                let loud = Float(0.02 + 0.1 * pow(abs(sin(time * 8.3 + sin(time * 2.1))), 1.3))
                microphone.onEvent(.samples([Float](repeating: loud, count: 534)))
                try await Task.sleep(for: .milliseconds(33))
            }
            snap(window, "\(name)-keyboard-1-speaking")
            dictation.discard()
            for shot in 2...4 {
                try await Task.sleep(for: .milliseconds(90))
                snap(window, "\(name)-keyboard-\(shot)")
            }
            try await Task.sleep(for: .seconds(1))
            snap(window, "\(name)-keyboard-5-discarded")
            dictation.forgetDiscarded()
            try await Task.sleep(for: .seconds(1))
            snap(window, "\(name)-keyboard-6-after")
            let langCode = ProcessInfo.processInfo.environment["LANG_CODE"] ?? "en"
            let locale = Locale(identifier: langCode)
            for (suffix, code, mb) in [("foreign-ask", "de", 35), ("foreign-long", "pt-BR", 35)] {
                let spoken = Language(code: code, tag: code, pack: code).sentenceName(in: locale)
                shared.foreignOffer = ForeignOffer(
                    recordingID: UUID(),
                    noteID: nil,
                    createdAt: .now,
                    duration: 6,
                    code: code,
                    languageName: spoken,
                    downloadMB: mb,
                    step: .asking,
                    surface: .keyboard,
                    expiresAt: .distantFuture
                )
                model.refresh()
                try await Task.sleep(for: .milliseconds(500))
                snap(window, "\(langCode)-\(name)-keyboard-\(suffix)")
            }
            window.isHidden = true
        }
    }

    private func snap(_ window: UIWindow, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        let folder = ProcessInfo.processInfo.environment["PICTURES"] ?? "/tmp"
        try? image.pngData()?.write(to: URL(filePath: "\(folder)/\(name).png"))
    }
}
