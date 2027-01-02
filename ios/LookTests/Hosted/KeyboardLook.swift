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
            func offer(_ code: String, _ step: ForeignOffer.Step) {
                var offer = ForeignOffer(
                    recordingID: UUID(),
                    noteID: nil,
                    createdAt: .now,
                    duration: 6,
                    code: code,
                    languageName: Language(code: code, tag: code, pack: code).sentenceName(in: locale),
                    downloadMB: 35,
                    step: step,
                    surface: .keyboard
                )
                offer.fromKeyboard = true
                offer.text = "Guten Tag, wie geht es dir?"
                shared.foreignOffer = offer
                model.refresh()
                model.canReplace = true
            }
            func picture(_ suffix: String) async throws {
                try await Task.sleep(for: .milliseconds(500))
                snap(window, "\(langCode)-\(name)-keyboard-\(suffix)")
            }
            let full = window.frame
            for width in [full.width, 360, 320] {
                window.frame = CGRect(x: 0, y: 0, width: width, height: full.height)
                let narrow = width == full.width ? "" : "-\(Int(width))"
                offer("de", .asking)
                try await picture("foreign-ask\(narrow)")
                offer("pt-BR", .asking)
                try await picture("foreign-long\(narrow)")
                offer("de", .done)
                try await picture("foreign-done\(narrow)")
            }
            window.frame = full
            offer("de", .asking)
            model.collapseForeignOffer()
            try await picture("foreign-collapsed")
            model.expandForeignOffer()
            window.traitOverrides.verticalSizeClass = .compact
            try await picture("foreign-landscape")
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
