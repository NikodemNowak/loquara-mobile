import AVFoundation
import os

@MainActor
final class Microphone: AudioCapture {
    private struct NotReady: Error {}

    private enum Use {
        case off, standby, recording
    }

    /// iOS may still be closing another audio session, such as Siri's or that of a call.
    private static let startDelays: [Duration] = [.milliseconds(100), .milliseconds(200), .milliseconds(400)]
    private static let resumeDelays: [Duration] = [
        .milliseconds(300), .seconds(1), .seconds(2), .seconds(3), .seconds(5),
    ]

    var onPaused: (Bool) -> Void = { _ in }
    var beforeResuming: () -> Void = {}

    private let session = AVAudioSession.sharedInstance()
    private var engine = AVAudioEngine()
    private let outlet = Outlet()
    private var use = Use.off
    private var choice = MicrophoneChoice.automatic
    private var isPaused = false
    private var resuming: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init() {
        observe()
    }

    var isPermitted: Bool { AVAudioApplication.shared.recordPermission == .granted }

    var usesHeadset: Bool {
        session.currentRoute.inputs.contains { $0.portType != .builtInMic }
    }

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func prepare() {
        guard use == .off, isPermitted else { return }
        try? configure()
    }

    func start(_ choice: MicrophoneChoice, into sink: @escaping SampleSink) async throws {
        outlet.open(sink)
        if use == .standby, engine.isRunning {
            use = .recording
            // Connecting a headset would interrupt what is already recorded.
            self.choice = choice == .automatic ? .phone : choice
            try? configure()
            return
        }
        self.choice = choice
        use = .recording
        var delays = Self.startDelays[...]
        while true {
            do {
                return try open()
            } catch {
                guard let delay = delays.popFirst() else {
                    Logger.loquara.error("The microphone did not start: \(error)")
                    stop()
                    throw error
                }
                try? await Task.sleep(for: delay)
                // Stopped meanwhile.
                if use != .recording { throw CancellationError() }
            }
        }
    }

    func switchToPhone() {
        guard use == .recording, choice != .phone else { return }
        choice = .phone
        reopen()
    }

    func resume() {
        guard isPaused else { return }
        resumeSoon()
    }

    func standBy() {
        outlet.close()
        guard use == .recording, !isPaused else { return stop() }
        use = .standby
        try? configure()
    }

    func stop() {
        guard use != .off else { return }
        use = .off
        isPaused = false
        resuming?.cancel()
        outlet.close()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Session

    private func open() throws {
        try configure()
        try session.setActive(true)
        // Only an active session knows its microphones.
        try? choosePort()
        try startEngine()
    }

    /// `.default` and not `.measurement`: that one turns off the gain for quiet voices, and iOS offers
    /// high-quality Bluetooth recording only with `.default`. `.voiceChat` would narrow the sound.
    ///
    /// Every variant mixes with other apps, as iOS lets only such a session start in the background.
    private func configure() throws {
        var options: AVAudioSession.CategoryOptions = [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]
        if use == .recording {
            options.insert(.duckOthers)
            // Only now, because it makes music on the headset sound like a phone call.
            if choice != .phone { options.insert(.allowBluetoothHFP) }
        }
        if #available(iOS 26, *), options.contains(.allowBluetoothHFP) {
            // Refused where it is not offered, as in the EU.
            let better = options.union(.bluetoothHighQualityRecording)
            if (try? session.setCategory(.playAndRecord, mode: .default, options: better)) == nil {
                try session.setCategory(.playAndRecord, mode: .default, options: options)
            }
        } else {
            try session.setCategory(.playAndRecord, mode: .default, options: options)
        }
        // A ringing phone stops the recording only once the call is answered.
        try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
    }

    private func choosePort() throws {
        let phone = session.availableInputs?.first { $0.portType == .builtInMic }
        try session.setPreferredInput(choice == .phone ? phone : nil)
    }

    // MARK: - Engine

    private func startEngine() throws {
        engine.stop()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw NotReady() }
        input.removeTap(onBus: 0)
        // Without a format the tap follows the hardware. A stale explicit format raises an
        // Objective-C exception that Swift cannot catch.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil, block: Self.tap(into: outlet))
        engine.prepare()
        try engine.start()
    }

    /// Runs on the audio thread.
    private nonisolated static func tap(into outlet: Outlet) -> AVAudioNodeTapBlock {
        let resampler = Resampler()
        return { buffer, _ in
            guard let sink = outlet.sink else { return }
            guard let converted = resampler.convert(buffer) else { return }
            guard let channel = converted.floatChannelData?[0] else { return }
            sink(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
        }
    }

    /// For a changed route or choice. Keeps what was already said.
    private func reopen() {
        beforeResuming()
        guard use != .off, !isPaused else { return }
        do {
            try open()
        } catch {
            Logger.loquara.error("The microphone did not continue: \(error)")
            pause()
        }
    }

    // MARK: - Interruptions

    private func pause() {
        guard use != .off, !isPaused else { return }
        isPaused = true
        engine.stop()
        onPaused(true)
        resumeSoon()
    }

    /// iOS does not say when some interruptions end, so this keeps trying.
    private func resumeSoon() {
        resuming?.cancel()
        // Without a running microphone iOS suspends the app soon.
        let time = BackgroundTask("microphone")
        resuming = Task {
            defer { time.end() }
            var delays = Self.resumeDelays[...]
            while !Task.isCancelled, isPaused {
                beforeResuming()
                guard isPaused else { return }
                if (try? open()) != nil {
                    isPaused = false
                    return onPaused(false)
                }
                try? await Task.sleep(for: delays.popFirst() ?? Self.resumeDelays.last!)
            }
        }
    }

    private func observe() {
        let center = NotificationCenter.default
        observers = [
            center.observe(AVAudioSession.interruptionNotification, object: session) { [weak self] in
                self?.onInterruption($0)
            },
            center.observe(AVAudioSession.routeChangeNotification, object: session) { [weak self] in
                self?.onRouteChange($0)
            },
            center.observe(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in
                guard let self else { return }
                // Everything made before is unusable now.
                engine = AVAudioEngine()
                reopen()
            },
            center.observe(.AVAudioEngineConfigurationChange) { [weak self] in
                guard let self, $0.object as? AVAudioEngine === engine else { return }
                reopenIfStopped()
            },
        ]
        if #available(iOS 27, *) {
            // iOS 27 replaces interruptions by these, which cannot miss their end.
            observers += [
                center.observe(AVAudioSession.didBecomeInactiveNotification, object: session) { [weak self] in
                    let context = $0.userInfo?[AVAudioSession.deactivationContextKey]
                    if (context as? AVAudioSession.DeactivationContext)?.source == .system { self?.pause() }
                },
                center.observe(AVAudioSession.resumptionRecommendationNotification, object: session) { [weak self] _ in
                    self?.resume()
                },
            ]
        }
    }

    private func onInterruption(_ notification: Notification) {
        let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        if type == AVAudioSession.InterruptionType.began.rawValue {
            pause()
        } else {
            // Even when iOS does not recommend it: the user has not finished.
            resume()
        }
    }

    private func onRouteChange(_ notification: Notification) {
        let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
        Task {
            // Usually the engine reports the change itself; this covers the rest.
            try? await Task.sleep(for: .milliseconds(300))
            reopenIfStopped()
        }
    }

    private func reopenIfStopped() {
        if !engine.isRunning { reopen() }
    }
}

/// Where the audio thread puts the sound; closed while standing by.
private final class Outlet: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SampleSink?

    var sink: SampleSink? { lock.withLock { current } }

    func open(_ sink: @escaping SampleSink) {
        lock.withLock { current = sink }
    }

    func close() {
        lock.withLock { current = nil }
    }
}
