import Foundation

final class FakeMicrophone: KeyboardMicrophone {
    var onEvent: (MicrophoneEvent) -> Void = { _ in }
    private(set) var isOn = false

    func start() { isOn = true }
    func stop() { isOn = false }
}

final class FakeCore: SpeechCore, @unchecked Sendable {
    let catalogue = Catalogue(
        languages: [Language(code: "pl", tag: "pl", pack: "pl")],
        packs: [Pack(key: "pl", languages: ["pl"], downloadBytes: 1)],
        sharedDownloadBytes: 0
    )
    var installed: Set<String> = ["pl"]
    var text: String? = " Cześć. "
    /// Called on the recognizing thread.
    var whileTranscribing: () -> Void = {}
    private(set) var heard = 0
    private(set) var unloads = 0

    func installedPacks() -> Set<String> { installed }
    func download(_ pack: String, progress: @escaping (Int64, Int64) -> Bool) throws {}
    func remove(_ pack: String) {}
    func preload(_ languages: [String]) {}
    func unload() { unloads += 1 }

    func transcribe(_ samples: [Float], languages: [String], vocabulary: [String]) throws -> Transcript {
        heard = samples.count
        whileTranscribing()
        guard let text else { throw RecognitionFailure(reason: "broken model") }
        return Transcript(text: text, language: "pl")
    }
}
