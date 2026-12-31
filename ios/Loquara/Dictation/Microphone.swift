import AVFoundation

@MainActor
final class Microphone: AudioCapture {
    private struct NotReady: Error {}
    /// The engine claims to run, but no sound arrives.
    private struct NoSound: Error {}

    private enum Use {
        case off, standby, recording
    }

    /// iOS may still be closing another audio session, such as Siri's or that of a call.
    private static let startDelays: [Duration] = [.zero, .milliseconds(200), .milliseconds(400)]
    /// How long the first sound may take. Bluetooth has to open a line first.
    private static let patience: Duration = .milliseconds(900)
    private static let headsetPatience: Duration = .milliseconds(2500)
    /// Between two tries to bring a microphone back that went dead while recording.
    private static let repairDelays: [TimeInterval] = [0, 1, 2, 4, 8]
    private static let resumeDelays: [Duration] = [
        .milliseconds(300), .seconds(1), .seconds(2), .seconds(3), .seconds(5),
    ]

    var onPaused: (Bool) -> Void = { _ in }
    var beforeResuming: () -> Void = {}

    private let session = AVAudioSession.sharedInstance()
    /// Every opening gets a new one: after a change of route an old one may run without ever delivering sound.
    private var engine: AVAudioEngine?
    private let outlet = Outlet()
    private var use = Use.off
    /// Tells a start that still waits for sound from a newer one.
    private var starts = 0
    private var choice = MicrophoneChoice.automatic
    private var quietsOthers = false
    private var isPaused = false
    private var resuming: Task<Void, Never>?
    private var watching: Task<Void, Never>?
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

    func start(_ choice: MicrophoneChoice, quietingOthers: Bool, into sink: @escaping SampleSink) async throws {
        outlet.open(sink)
        let wasStandingBy = use == .standby && engine?.isRunning == true
        self.choice = choice
        quietsOthers = quietingOthers
        use = .recording
        starts += 1
        let start = starts
        /// After every wait: the user may have stopped meanwhile, and nothing may open the microphone then.
        func checkWanted() throws {
            guard use == .recording, starts == start else { throw CancellationError() }
        }
        if wasStandingBy {
            try? configure()
            let isAlive = await deliversSound()
            try checkWanted()
            if isAlive { return watch() }
            Diary.note("microphone: standby was dead")
        }
        var delays = Self.startDelays[...]
        while true {
            do {
                try open()
                let isAlive = await deliversSound()
                try checkWanted()
                guard isAlive else { throw NoSound() }
                return watch()
            } catch {
                try checkWanted()
                Diary.note("microphone: did not start, \(error), \(route)")
                guard let delay = delays.popFirst() else {
                    stop()
                    throw error
                }
                // Lets iOS set everything up anew.
                closeEngine()
                try? session.setActive(false)
                try? await Task.sleep(for: delay)
                try checkWanted()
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
        watching?.cancel()
        outlet.close()
        closeEngine()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Session

    private func open() throws {
        guard use != .off else { throw CancellationError() }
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
            if quietsOthers { options.insert(.duckOthers) }
            // Only on request: opening the line takes seconds, it narrows the sound, and music on the headset
            // turns into a phone call. The phone usually hears better.
            if choice == .headset { options.insert(.allowBluetoothHFP) }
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
        let inputs = session.availableInputs ?? []
        let phone = inputs.first { $0.portType == .builtInMic }
        let wired = inputs.first { [.headsetMic, .usbAudio, .carAudio].contains($0.portType) }
        let input =
            switch choice {
            case .automatic: wired ?? phone
            case .phone: phone
            case .headset: inputs.first { $0.portType != .builtInMic }
            }
        try session.setPreferredInput(input)
    }

    // MARK: - Engine

    private func startEngine() throws {
        closeEngine()
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw NotReady() }
        // Without a format the tap follows the hardware. A stale explicit format raises an
        // Objective-C exception that Swift cannot catch.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil, block: Self.tap(into: outlet))
        engine.prepare()
        outlet.reset()
        try engine.start()
        Diary.note("microphone: opened, \(Int(format.sampleRate)) Hz, \(route)")
    }

    private func closeEngine() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private var route: String {
        session.currentRoute.inputs.map(\.portType.rawValue).joined(separator: "+")
    }

    /// Waits for the first sound. Nothing of it is lost, as the outlet is already open.
    private func deliversSound() async -> Bool {
        let before = outlet.arrivals
        let start = ContinuousClock.now
        let patience = usesHeadset ? Self.headsetPatience : Self.patience
        while ContinuousClock.now - start < patience {
            if outlet.arrivals != before { return true }
            try? await Task.sleep(for: .milliseconds(15))
            guard use != .off else { return false }
        }
        return false
    }

    /// iOS does not report every microphone that goes dead, so this looks for itself and opens it again.
    private func watch() {
        watching?.cancel()
        watching = Task {
            var arrivals = outlet.arrivals
            var repairs = 0
            var repairedAt = Date.distantPast
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, use != .off else { return }
                defer { arrivals = outlet.arrivals }
                guard !isPaused, outlet.arrivals == arrivals || outlet.isSilent else {
                    if !isPaused, outlet.hasHeardSound { repairs = 0 }
                    continue
                }
                let delay = Self.repairDelays[min(repairs, Self.repairDelays.count - 1)]
                guard Date.now.timeIntervalSince(repairedAt) > delay else { continue }
                Diary.note("microphone: \(outlet.arrivals == arrivals ? "went dead" : "delivers zeros"), \(route)")
                repairs += 1
                repairedAt = .now
                reopen()
            }
        }
    }

    /// Runs on the audio thread.
    private nonisolated static func tap(into outlet: Outlet) -> AVAudioNodeTapBlock {
        let resampler = Resampler()
        return { buffer, _ in
            outlet.note(buffer)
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
            Diary.note("microphone: did not continue, \(error)")
            pause()
        }
    }

    // MARK: - Interruptions

    private func pause() {
        guard use != .off, !isPaused else { return }
        Diary.note("microphone: taken away")
        isPaused = true
        closeEngine()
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
                engine = nil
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
        if engine?.isRunning != true { reopen() }
    }
}

/// Where the audio thread puts the sound; closed while standing by.
private final class Outlet: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SampleSink?
    private var count = 0
    private var silentSince: Date?
    private var hasHeard = false

    /// How many pieces of sound came so far, heard by somebody or not.
    var arrivals: Int { lock.withLock { count } }

    /// Since the microphone was opened.
    var hasHeardSound: Bool { lock.withLock { hasHeard } }

    /// Only zeros for a while, though a microphone always hears some noise. One that worked gets more time:
    /// headsets may be silent between words, and opening it again would cost the next ones.
    var isSilent: Bool {
        lock.withLock { silentSince.map { -$0.timeIntervalSinceNow > (hasHeard ? 10 : 2) } ?? false }
    }

    /// A microphone was opened, so what the last one did no longer counts.
    func reset() {
        lock.withLock {
            silentSince = nil
            hasHeard = false
        }
    }

    func note(_ buffer: AVAudioPCMBuffer) {
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength))
        let hasSound = samples.contains { $0 != 0 }
        lock.withLock {
            count += 1
            silentSince = hasSound ? nil : silentSince ?? .now
            if hasSound { hasHeard = true }
        }
    }

    var sink: SampleSink? { lock.withLock { current } }

    func open(_ sink: @escaping SampleSink) {
        lock.withLock { current = sink }
    }

    func close() {
        lock.withLock {
            current = nil
            silentSince = nil
        }
    }
}
