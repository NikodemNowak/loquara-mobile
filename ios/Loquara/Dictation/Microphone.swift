import AVFoundation
import os

@MainActor
protocol AudioCapture: AnyObject {
    var onLevel: (Float) -> Void { get set }

    /// The recording has to end: it is too long, or another app took the microphone. `stop` still
    /// returns what was said.
    var onEnd: () -> Void { get set }

    /// Asks the user the first time.
    func requestPermission() async -> Bool

    func start() async throws

    /// Returns 16 kHz mono samples.
    func stop() -> [Float]
}

@MainActor
final class Microphone: AudioCapture {
    private struct NotReady: Error {}

    var onLevel: (Float) -> Void = { _ in }
    var onEnd: () -> Void = {}

    private let engine = AVAudioEngine()
    private let samples = SampleBuffer()
    private var isCapturing = false
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers = [
            center.observe(AVAudioSession.interruptionNotification, object: session) { [weak self] in
                self?.onInterruption($0)
            },
            center.observe(AVAudioSession.routeChangeNotification, object: session) { [weak self] in
                self?.onRouteChange($0)
            },
            center.observe(.AVAudioEngineConfigurationChange, object: engine) { [weak self] _ in
                self?.resume()
            },
        ]
    }

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start() async throws {
        do {
            try await activateSession()
            _ = samples.drain()
            try startEngine()
            isCapturing = true
        } catch {
            Logger.loquara.error("The microphone did not start: \(error)")
            release()
            throw error
        }
    }

    func stop() -> [Float] {
        isCapturing = false
        release()
        return samples.drain()
    }

    private func release() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Right after an Action Button launch another audio session (Siri, a call that just ended) may
    /// still be closing, so a failed activation is tried again.
    private func activateSession() async throws {
        let session = AVAudioSession.sharedInstance()
        var attemptsLeft = 4
        while true {
            do {
                try session.setCategory(
                    .playAndRecord,
                    mode: .measurement,
                    options: [.duckOthers, .allowBluetooth, .defaultToSpeaker]
                )
                return try session.setActive(true)
            } catch {
                attemptsLeft -= 1
                if attemptsLeft == 0 { throw error }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func startEngine() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw NotReady() }
        input.removeTap(onBus: 0)
        // Without a format the tap follows the hardware. A stale explicit format raises an
        // Objective-C exception that Swift cannot catch.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil, block: tap())
        engine.prepare()
        try engine.start()
    }

    private func tap() -> AVAudioNodeTapBlock {
        Self.tap(into: samples) { [weak self] outcome in
            guard let self, isCapturing else { return }
            if let level = outcome.level { onLevel(level) }
            if outcome.isFull { onEnd() }
        }
    }

    /// Runs on the audio thread.
    private nonisolated static func tap(
        into samples: SampleBuffer,
        report: @escaping @MainActor (SampleBuffer.Outcome) -> Void
    ) -> AVAudioNodeTapBlock {
        let resampler = Resampler()
        return { buffer, _ in
            guard let converted = resampler.convert(buffer), let channel = converted.floatChannelData?[0] else {
                return
            }
            let outcome = samples.append(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
            if outcome.level != nil || outcome.isFull {
                Task { @MainActor in report(outcome) }
            }
        }
    }

    /// Connecting or removing headphones stops the engine. This continues on the new microphone and
    /// keeps what was already said.
    private func resume() {
        guard isCapturing else { return }
        do {
            engine.stop()
            try startEngine()
        } catch {
            Logger.loquara.error("The microphone did not continue: \(error)")
            onEnd()
        }
    }

    private func onInterruption(_ notification: Notification) {
        let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        if isCapturing, type == AVAudioSession.InterruptionType.began.rawValue { onEnd() }
    }

    private func onRouteChange(_ notification: Notification) {
        let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
        Task {
            // Usually the engine reports the change itself; this covers the rest.
            try? await Task.sleep(for: .milliseconds(300))
            if !engine.isRunning { resume() }
        }
    }
}
