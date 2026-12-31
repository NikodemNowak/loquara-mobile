import Foundation

/// A microphone that keeps recording through calls, other apps and headsets that come and go.
@MainActor
protocol AudioCapture: AnyObject {
    /// Something took the microphone away, or it is back.
    var onPaused: (Bool) -> Void { get set }

    /// Called before the microphone opens again by itself. `stop()` prevents that.
    var beforeResuming: () -> Void { get set }

    var isPermitted: Bool { get }

    /// The sound comes from a headset that could be replaced by the phone.
    var usesHeadset: Bool { get }

    /// Asks the user the first time.
    func requestPermission() async -> Bool

    /// Does early what would delay the start, without touching the sound of other apps.
    func prepare()

    /// At once while standing by.
    ///
    /// `quietingOthers` turns down the music of other apps until `stop()`; iOS does not undo it any sooner.
    func start(_ choice: MicrophoneChoice, quietingOthers: Bool, into sink: @escaping SampleSink) async throws

    /// Goes on with the phone's own microphone.
    func switchToPhone()

    /// Tries to go on after a pause, which iOS does not always announce.
    func resume()

    /// Nothing is recorded any more, but the microphone stays open.
    func standBy()

    func stop()
}
