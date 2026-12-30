import ActivityKit
import AVFoundation
import Foundation
import UIKit

private final class AudioCaptureBuffer: @unchecked Sendable {
    static let maxSamples = 16_000 * 60 * 10 // 10 minutes at 16 kHz mono

    private let lock = NSLock()
    private var samples: [Float] = []
    private var lastRmsTime: CFAbsoluteTime = 0

    func reset(keepingCapacity: Bool = true) {
        lock.lock()
        samples.removeAll(keepingCapacity: keepingCapacity)
        lastRmsTime = 0
        lock.unlock()
    }

    func append(pointer: UnsafePointer<Float>, count: Int) -> (rms: Float?, hitLimit: Bool) {
        lock.lock()
        defer { lock.unlock() }

        let remaining = Self.maxSamples - samples.count
        guard remaining > 0 else {
            return (nil, true)
        }
        let toCopy = min(count, remaining)
        let buffer = UnsafeBufferPointer(start: pointer, count: toCopy)
        samples.append(contentsOf: buffer)
        let hitLimit = samples.count >= Self.maxSamples

        let now = CFAbsoluteTimeGetCurrent()
        var scaledRms: Float?
        if now - lastRmsTime >= 0.05 { // ~20 Hz throttle
            lastRmsTime = now
            var sum = 0.0
            for i in 0..<toCopy {
                let s = Double(pointer[i])
                sum += s * s
            }
            let rms = Float(sqrt(sum / Double(max(1, toCopy))))
            scaledRms = min(1, rms * 11)
        }
        return (scaledRms, hitLimit)
    }

    func drain() -> [Float] {
        var out: [Float] = []
        lock.lock()
        swap(&out, &samples)
        lastRmsTime = 0
        lock.unlock()
        return out
    }
}

/// Resamples whatever the microphone delivers to 16 kHz mono. Used only on the
/// audio tap's thread; the converter follows format changes (e.g. AirPods).
private final class TapResampler: @unchecked Sendable {
    private let target: AVAudioFormat
    private var converter: AVAudioConverter?

    init(target: AVAudioFormat) {
        self.target = target
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.format.sampleRate > 0 else { return nil }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { return nil }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var error: NSError?
        var provided = false
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        return status == .error ? nil : out
    }
}

@MainActor
public final class RecordingController: ObservableObject {
    public static let shared = RecordingController()

    @Published public var isRecording = false
    @Published public var isTranscribing = false
    /// Waiting for the permission prompt or the audio session.
    @Published public var isStarting = false
    @Published public var modelInstalled = LoquaraCoreBridge.isModelInstalled()
    @Published public var isDownloading = false
    @Published public var downloadProgress: Double?
    @Published public var micPermissionDenied = false
    @Published public var lastText = LoquaraShared.lastText
    @Published public var lastDurationMs: Int = LoquaraShared.history.first?.durationMs ?? 0
    @Published public var lastDecodeMs: Int = LoquaraShared.history.first?.decodeMs ?? 0
    @Published public var history = LoquaraShared.history
    @Published public var vocabulary = LoquaraShared.vocabulary
    @Published public var language = LoquaraShared.language
    @Published public var error: String?
    @Published public var level: Float = 0
    @Published public var recordingElapsed: TimeInterval = 0
    @Published public var showQuickOverlay = false
    @Published public var quickOverlayResult: String?

    private let bridge = LoquaraCoreBridge()
    private let audioEngine = AVAudioEngine()
    private let captureBuffer = AudioCaptureBuffer()
    private var currentActivity: Activity<LoquaraActivityAttributes>?
    private var elapsedTimer: Timer?
    private var recordingStartedAt: Date?
    private var audioObservers: [NSObjectProtocol] = []
    private var transcribeBgTask: UIBackgroundTaskIdentifier = .invalid
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private let impactLight = UIImpactFeedbackGenerator(style: .light)
    private let notificationHaptic = UINotificationFeedbackGenerator()

    private init() {
        impactMedium.prepare()
        impactLight.prepare()
        notificationHaptic.prepare()
        clearStateOfPreviousRun()
        registerAudioObservers()
        registerRemoteControl()
    }

    /// If iOS killed the app mid-recording, the keyboard and the Dynamic Island
    /// would otherwise show "recording" forever.
    private func clearStateOfPreviousRun() {
        LoquaraShared.isTranscribing = false
        LoquaraShared.isRecording = false
        let stale = Activity<LoquaraActivityAttributes>.activities
        guard !stale.isEmpty else { return }
        Task {
            for activity in stale {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func registerRemoteControl() {
        let center = NotificationCenter.default
        for name in [LoquaraShared.toggleRequested, UIApplication.didBecomeActiveNotification] {
            audioObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.processPendingToggle()
                }
            })
        }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                Task { @MainActor in
                    RecordingController.shared.stopAndTranscribe()
                }
            },
            LoquaraShared.stopRequestedNotification,
            nil,
            .deliverImmediately
        )
    }

    deinit {
        let center = NotificationCenter.default
        for observer in audioObservers {
            center.removeObserver(observer)
        }
    }

    private func registerAudioObservers() {
        let center = NotificationCenter.default
        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType),
                  type == .began else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.stopAndTranscribe()
            }
        }

        let routeChange = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
                  reason == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                // Usually the engine reports the change itself; this covers the rest.
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let self, self.isRecording, !self.audioEngine.isRunning else { return }
                self.resumeCapture()
            }
        }

        let configChange = center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.resumeCapture()
            }
        }

        audioObservers = [interruption, routeChange, configChange]
    }

    public var lastRealtimeMultiplier: Int? {
        guard lastDurationMs > 0, lastDecodeMs > 0 else { return nil }
        return max(1, Int((Double(lastDurationMs) / Double(lastDecodeMs)).rounded()))
    }

    public static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    public func handleDeepLink(_ url: URL) {
        guard url.scheme == "loquara", url.host == "record" else { return }
        if url.path == "/stop" {
            stopAndTranscribe()
        } else if url.path == "/toggle", LoquaraShared.consumeKeyboardRequest() {
            // Without the keyboard's mark the URL only opens the app.
            LoquaraShared.requestPendingToggle()
            processPendingToggle()
        }
    }

    /// iOS refuses the microphone until the app is active, so a request that
    /// arrives earlier waits for `didBecomeActive`.
    public func processPendingToggle() {
        guard UIApplication.shared.applicationState == .active,
              LoquaraShared.consumePendingToggle() else { return }
        showQuickOverlay = true
        quickOverlayResult = nil
        toggle()
    }

    public func dismissQuickOverlay() {
        showQuickOverlay = false
        quickOverlayResult = nil
    }

    public func toggle() {
        if isRecording {
            stopAndTranscribe()
        } else {
            startRecording()
        }
    }

    public func setLanguage(_ code: String) {
        let normalized = ["pl", "cs", "sk"].contains(code) ? code : "pl"
        language = normalized
        LoquaraShared.language = normalized
        bridge.setLanguage(normalized)
        impactLight.impactOccurred()
    }

    public func startRecording() {
        guard !isRecording, !isTranscribing, !isStarting else { return }
        guard modelInstalled else {
            error = "Pobierz najpierw model TinyASR (~32 MiB)."
            notificationHaptic.notificationOccurred(.warning)
            return
        }
        error = nil

        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            micPermissionDenied = false
            beginAudioCapture()
        case .denied:
            micPermissionDenied = true
            error = "Brak dostępu do mikrofonu. Włącz uprawnienie w Ustawieniach."
            notificationHaptic.notificationOccurred(.error)
        case .undetermined:
            isStarting = true
            Task { @MainActor in
                let granted = await AVAudioApplication.requestRecordPermission()
                self.isStarting = false
                if granted {
                    self.micPermissionDenied = false
                    self.beginAudioCapture()
                } else {
                    self.micPermissionDenied = true
                    self.error = "Brak dostępu do mikrofonu. Włącz uprawnienie w Ustawieniach."
                    self.notificationHaptic.notificationOccurred(.error)
                }
            }
        @unknown default:
            beginAudioCapture()
        }
    }

    private func beginAudioCapture() {
        guard !isRecording, !isTranscribing, !isStarting else { return }
        isStarting = true
        quickOverlayResult = nil
        bridge.preload()
        Task { @MainActor in
            defer { self.isStarting = false }
            do {
                try await self.activateAudioSession()
                self.captureBuffer.reset(keepingCapacity: true)
                try self.startEngine()
                self.isRecording = true
                self.startElapsedTimer()
                LoquaraShared.isRecording = true
                self.impactMedium.impactOccurred()
                self.startLiveActivity()
            } catch {
                self.audioEngine.inputNode.removeTap(onBus: 0)
                self.audioEngine.stop()
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                self.error = "Nie udało się uruchomić mikrofonu. Spróbuj ponownie. (\(error.localizedDescription))"
                self.notificationHaptic.notificationOccurred(.error)
            }
        }
    }

    /// Right after an Action Button launch another audio session (Siri, a call
    /// that just ended) may still be closing, so a failed activation is retried.
    private func activateAudioSession() async throws {
        let session = AVAudioSession.sharedInstance()
        let attempts = 4
        for attempt in 1...attempts {
            do {
                try session.setCategory(
                    .playAndRecord,
                    mode: .measurement,
                    options: [.duckOthers, .allowBluetooth, .defaultToSpeaker]
                )
                try session.setActive(true, options: [])
                return
            } catch {
                if attempt == attempts { throw error }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func startEngine() throws {
        let input = audioEngine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "LoquaraAudio", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "Mikrofon nie jest gotowy"
            ])
        }
        let captureBuffer = self.captureBuffer
        let resampler = TapResampler(target: targetFormat)

        input.removeTap(onBus: 0)
        // `format: nil` follows the hardware; a stale explicit format raises an
        // Objective-C exception that Swift cannot catch.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let outBuf = resampler.convert(buffer),
                  let chan = outBuf.floatChannelData?[0] else { return }
            let count = Int(outBuf.frameLength)
            guard count > 0 else { return }

            let (scaledRms, hitLimit) = captureBuffer.append(pointer: chan, count: count)
            if let scaled = scaledRms {
                Task { @MainActor [weak self] in
                    if let self, self.isRecording {
                        self.level = scaled
                    }
                }
            }
            if hitLimit {
                Task { @MainActor [weak self] in
                    guard let self, self.isRecording else { return }
                    self.stopAndTranscribe()
                }
            }
        }
        audioEngine.prepare()
        try audioEngine.start()
    }

    /// Connecting or removing headphones stops the engine. Continue on the new
    /// microphone and keep what was already said.
    private func resumeCapture() {
        guard isRecording else { return }
        do {
            audioEngine.stop()
            try startEngine()
        } catch {
            stopAndTranscribe()
        }
    }

    public func cancelRecording() {
        guard isRecording else {
            dismissQuickOverlay()
            return
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        stopElapsedTimer()
        isRecording = false
        isTranscribing = false
        level = 0
        LoquaraShared.isRecording = false

        captureBuffer.reset(keepingCapacity: false)

        if let existing = currentActivity {
            Task {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
            currentActivity = nil
        }

        impactLight.impactOccurred()
        dismissQuickOverlay()
    }

    private func endTranscribeBackgroundTask() {
        if transcribeBgTask != .invalid {
            let id = transcribeBgTask
            transcribeBgTask = .invalid
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    public func stopAndTranscribe() {
        guard isRecording else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        stopElapsedTimer()
        isRecording = false
        isTranscribing = true
        level = 0
        LoquaraShared.isTranscribing = true
        LoquaraShared.isRecording = false
        impactLight.impactOccurred()
        updateLiveActivity(isRecording: false, status: "Dekodowanie TinyASR…")

        endTranscribeBackgroundTask()
        transcribeBgTask = UIApplication.shared.beginBackgroundTask(withName: "LoquaraTranscribe") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endTranscribeBackgroundTask()
            }
        }

        let captured = captureBuffer.drain()
        let durationMs = Int((Double(captured.count) / 16_000.0) * 1000.0)
        let currentLang = language

        Task {
            defer {
                self.endTranscribeBackgroundTask()
            }
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                bridge.setLanguage(currentLang)
                let text = try await bridge.transcribe(samples: captured, beam: 0)
                let decodeMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                LoquaraShared.isTranscribing = false
                if !clean.isEmpty {
                    UIPasteboard.general.string = clean
                    LoquaraShared.storeCompletedUtterance(text: clean, durationMs: durationMs, decodeMs: decodeMs)
                    self.lastText = clean
                    self.lastDurationMs = durationMs
                    self.lastDecodeMs = decodeMs
                    self.history = LoquaraShared.history
                    if self.showQuickOverlay {
                        self.quickOverlayResult = clean
                    }
                    self.notificationHaptic.notificationOccurred(.success)
                } else {
                    self.error = "Nie wykryto mowy. Spróbuj ponownie."
                    self.notificationHaptic.notificationOccurred(.warning)
                }
                self.isTranscribing = false
                self.endLiveActivity(
                    finalText: clean.isEmpty ? "Brak wykrytej mowy" : "Gotowe · \(decodeMs) ms",
                    preview: clean
                )
            } catch {
                self.error = error.localizedDescription
                LoquaraShared.isTranscribing = false
                self.isTranscribing = false
                self.notificationHaptic.notificationOccurred(.error)
                self.endLiveActivity(finalText: "Błąd dekodowania", preview: "")
            }
        }
    }

    private func startElapsedTimer() {
        stopElapsedTimer()
        let started = Date()
        recordingStartedAt = started
        recordingElapsed = 0
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRecording, let start = self.recordingStartedAt else { return }
                self.recordingElapsed = Date().timeIntervalSince(start)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        recordingStartedAt = nil
        recordingElapsed = 0
    }

    public func downloadModel() {
        guard !isDownloading else { return }
        isDownloading = true
        downloadProgress = 0
        error = nil
        Task.detached(priority: .userInitiated) {
            var lastReport: CFAbsoluteTime = 0
            do {
                try LoquaraCoreBridge.downloadModel { downloaded, total in
                    guard total > 0 else { return }
                    let now = CFAbsoluteTimeGetCurrent()
                    let fraction = min(1.0, max(0.0, Double(downloaded) / Double(total)))
                    if now - lastReport >= 0.08 || downloaded >= total {
                        lastReport = now
                        Task { @MainActor in
                            RecordingController.shared.downloadProgress = fraction
                        }
                    }
                }
                await MainActor.run {
                    self.modelInstalled = true
                    self.downloadProgress = nil
                    self.isDownloading = false
                    self.notificationHaptic.notificationOccurred(.success)
                }
            } catch {
                await MainActor.run {
                    self.error = error.localizedDescription
                    self.downloadProgress = nil
                    self.isDownloading = false
                    self.notificationHaptic.notificationOccurred(.error)
                }
            }
        }
    }

    public func copyToClipboard(_ text: String) {
        UIPasteboard.general.string = text
        impactLight.impactOccurred()
    }

    public func deleteHistoryItem(id: String) {
        LoquaraShared.deleteHistoryItem(id: id)
        history = LoquaraShared.history
        if let first = history.first {
            lastText = first.text
            lastDurationMs = first.durationMs
            lastDecodeMs = first.decodeMs
        } else {
            lastText = ""
            lastDurationMs = 0
            lastDecodeMs = 0
        }
        LoquaraShared.lastText = lastText
        impactLight.impactOccurred()
    }

    public func clearHistory() {
        LoquaraShared.clearHistory()
        history = []
        lastText = ""
        lastDurationMs = 0
        lastDecodeMs = 0
        LoquaraShared.lastText = ""
        impactLight.impactOccurred()
    }

    public func addVocab(_ raw: String) {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        if !vocabulary.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
            vocabulary.append(term)
            LoquaraShared.vocabulary = vocabulary
            bridge.setContext(vocabulary)
            impactLight.impactOccurred()
        }
    }

    public func removeVocab(at offsets: IndexSet) {
        vocabulary.remove(atOffsets: offsets)
        LoquaraShared.vocabulary = vocabulary
        bridge.setContext(vocabulary)
    }

    public func removeVocabTerm(_ term: String) {
        vocabulary.removeAll { $0 == term }
        LoquaraShared.vocabulary = vocabulary
        bridge.setContext(vocabulary)
    }

    private func startLiveActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let existing = currentActivity {
            Task {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
            currentActivity = nil
        }
        let attrs = LoquaraActivityAttributes(startedAt: Date())
        let state = LoquaraActivityAttributes.ContentState(
            isRecording: true,
            statusText: "Słucham…",
            previewText: ""
        )
        currentActivity = try? Activity.request(
            attributes: attrs,
            content: .init(state: state, staleDate: nil)
        )
    }

    private func updateLiveActivity(isRecording: Bool, status: String, preview: String = "") {
        guard let act = currentActivity else { return }
        let state = LoquaraActivityAttributes.ContentState(
            isRecording: isRecording,
            statusText: status,
            previewText: preview
        )
        Task {
            await act.update(.init(state: state, staleDate: nil))
        }
    }

    private func endLiveActivity(finalText: String, preview: String) {
        guard let act = currentActivity else { return }
        let state = LoquaraActivityAttributes.ContentState(
            isRecording: false,
            statusText: finalText,
            previewText: String(preview.prefix(80))
        )
        Task {
            await act.end(.init(state: state, staleDate: nil), dismissalPolicy: .after(.now + 3))
        }
        currentActivity = nil
    }
}
