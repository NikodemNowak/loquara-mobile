import SwiftUI
import XCTest

private final class SilentMicrophone: KeyboardMicrophone {
    var onEvent: (MicrophoneEvent) -> Void = { _ in }
    func start() {}
    func stop() {}
}

private final class SlowCore: SpeechCore, @unchecked Sendable {
    let catalogue = Catalogue(
        languages: [Language(code: "pl", tag: "pl", pack: "pl"), Language(code: "en", tag: "en", pack: "pl")],
        packs: [Pack(key: "pl", languages: ["pl", "en"], downloadBytes: 1)],
        sharedDownloadBytes: 0
    )
    func installedPacks() -> Set<String> { ["pl"] }
    func download(_ pack: String, progress: @escaping (Int64, Int64) -> Bool) throws {}
    func remove(_ pack: String) {}
    func preload(_ languages: [String]) {}
    func unload() {}
    func transcribe(_ samples: [Float], languages: [String], vocabulary: [String]) throws -> Transcript {
        Thread.sleep(forTimeInterval: 1)
        return Transcript(text: "Będę za dziesięć minut, zamów mi kawę.", language: "pl")
    }
}

/// The keyboard in states that a simulator cannot reach by itself.
@MainActor
final class KeyboardLook: XCTestCase {
    func testStates() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        for style in [UIUserInterfaceStyle.dark, .light] {
            let name = style == .dark ? "dark" : "light"
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            let shared = SharedState(defaults: UserDefaults(suiteName: UUID().uuidString)!)
            shared.lastNote = "x"
            shared.languages = ["pl", "en"].map { Language(code: $0, tag: $0, pack: "pl") }
            let settings = SettingsStore(file: folder.appending(path: "settings.json"))
            settings.update { $0.with(\.languages, ["pl", "en"]) }
            let microphone = SilentMicrophone()
            let dictation = KeyboardDictation(
                core: SlowCore(),
                microphone: microphone,
                settings: settings,
                shared: shared,
                inbox: NoteInbox(folder: folder),
                recognition: RecognitionGuard(defaults: shared.defaults, build: "1", availableMemory: { nil }),
                copy: { _ in }
            )
            dictation.onText = { text, _ in
                SharedState.group.lastNote = text
                return true
            }
            let model = KeyboardModel(settings: settings, dictation: dictation, shared: shared)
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
            snap(window, "keyboard_\(name)_1_rest")
            XCTAssertTrue(dictation.start())
            microphone.onEvent(.started)
            for step in 0..<150 {
                let time = Double(step) * 0.033
                let loud = Float(0.02 + 0.1 * pow(abs(sin(time * 8.3 + sin(time * 2.1))), 1.3))
                microphone.onEvent(.samples([Float](repeating: loud, count: 534)))
                try await Task.sleep(for: .milliseconds(33))
                if step == 80 || step == 100 { snap(window, "keyboard_\(name)_2_recording\(step)") }
            }
            let end = dictation.finish()
            try await Task.sleep(for: .seconds(0.8))
            snap(window, "keyboard_\(name)_3_recognizing")
            await end?.value
            try await Task.sleep(for: .seconds(0.45))
            snap(window, "keyboard_\(name)_4_result")
            try await Task.sleep(for: .seconds(1))
            window.isHidden = true
        }
    }

    private func snap(_ window: UIWindow, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
