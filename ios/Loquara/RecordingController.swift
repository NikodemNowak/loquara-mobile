import ActivityKit
import AVFoundation
import Foundation
import UIKit

@MainActor
public final class RecordingController: ObservableObject {
    public static let shared = RecordingController()

    @Published public var isRecording = false
    @Published public var isTranscribing = false
    @Published public var modelInstalled = LoquaraCoreBridge.isModelInstalled()
    @Published public var isDownloading = false
    @Published public var lastText = LoquaraShared.lastText
    @Published public var lastDurationMs: Int = LoquaraShared.history.first?.durationMs ?? 0
    @Published public var lastDecodeMs: Int = LoquaraShared.history.first?.decodeMs ?? 0
    @Published public var history = LoquaraShared.history
    @Published public var vocabulary = LoquaraShared.vocabulary
    @Published public var language = LoquaraShared.language
    @Published public var error: String?
    @Published public var level: Float = 0
    @Published public var launchedFromKeyboard = false
    @Published public var recordingElapsed: TimeInterval = 0
    @Published public var showQuickOverlay = false
    @Published public var quickOverlayResult: String?

    private let bridge = LoquaraCoreBridge()
    private let audioEngine = AVAudioEngine()
    private var samples: [Float] = []
    private let sampleLock = NSLock()
    private var currentActivity: Activity<LoquaraActivityAttributes>?
    private var elapsedTimer: Timer?
    private var recordingStartedAt: Date?
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private let impactLight = UIImpactFeedbackGenerator(style: .light)
    private let notificationHaptic = UINotificationFeedbackGenerator()

    private init() {
        impactMedium.prepare()
        impactLight.prepare()
        notificationHaptic.prepare()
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

    public func handleDeepLink(fromKeyboard: Bool) {
        launchedFromKeyboard = fromKeyboard
        if fromKeyboard {
            showQuickOverlay = true
            quickOverlayResult = nil
        }
        toggle()
    }

    public func dismissQuickOverlay() {
        showQuickOverlay = false
        launchedFromKeyboard = false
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
        guard !isRecording, !isTranscribing else { return }
        guard modelInstalled else {
            error = "Pobierz najpierw model TinyASR (~32 MiB)."
            notificationHaptic.notificationOccurred(.warning)
            return
        }
        error = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.duckOthers, .allowBluetooth, .defaultToSpeaker]
            )
            try session.setActive(true, options: [])

            let input = audioEngine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                throw NSError(domain: "LoquaraAudio", code: 10, userInfo: [
                    NSLocalizedDescriptionKey: "Mikrofon nie jest gotowy. Sprawdź uprawnienia w Ustawieniach."
                ])
            }
            let converter = AVAudioConverter(from: inputFormat, to: targetFormat)

            sampleLock.lock()
            samples.removeAll(keepingCapacity: true)
            sampleLock.unlock()

            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
                guard let self, let converter else { return }
                let ratio = 16_000.0 / inputFormat.sampleRate
                let cap = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
                guard let outBuf = AVAudioPCMBuffer(pcmFormat: self.targetFormat, frameCapacity: cap) else { return }
                var err: NSError?
                let status = converter.convert(to: outBuf, error: &err) { _, outStatus in
                    outStatus.pointee = .haveData
                    return buffer
                }
                guard status != .error, let chan = outBuf.floatChannelData?[0] else { return }
                let count = Int(outBuf.frameLength)
                let slice = Array(UnsafeBufferPointer(start: chan, count: count))
                self.sampleLock.lock()
                self.samples.append(contentsOf: slice)
                self.sampleLock.unlock()

                let sum = slice.reduce(0.0) { $0 + Double($1 * $1) }
                let rms = Float(sqrt(sum / Double(max(1, count))))
                let scaled = min(1, rms * 11)
                Task { @MainActor in
                    if self.isRecording {
                        self.level = scaled
                    }
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            isRecording = true
            quickOverlayResult = nil
            startElapsedTimer()
            LoquaraShared.isRecording = true
            impactMedium.impactOccurred()
            startLiveActivity()
        } catch {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            stopElapsedTimer()
            self.error = error.localizedDescription
            self.isRecording = false
            LoquaraShared.isRecording = false
            notificationHaptic.notificationOccurred(.error)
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

        sampleLock.lock()
        samples.removeAll(keepingCapacity: false)
        sampleLock.unlock()

        if let existing = currentActivity {
            Task {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
            currentActivity = nil
        }

        impactLight.impactOccurred()
        dismissQuickOverlay()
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
        LoquaraShared.isRecording = false
        impactLight.impactOccurred()
        updateLiveActivity(isRecording: false, status: "Dekodowanie TinyASR…")

        sampleLock.lock()
        let captured = samples
        samples.removeAll(keepingCapacity: false)
        sampleLock.unlock()

        let durationMs = Int((Double(captured.count) / 16_000.0) * 1000.0)
        let currentLang = language

        Task {
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                bridge.setLanguage(currentLang)
                let text = try await bridge.transcribe(samples: captured, beam: 0)
                let decodeMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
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
                } else if self.showQuickOverlay {
                    self.quickOverlayResult = ""
                }
                self.isTranscribing = false
                self.endLiveActivity(
                    finalText: clean.isEmpty ? "Brak wykrytej mowy" : "Gotowe · \(decodeMs) ms",
                    preview: clean
                )
            } catch {
                self.error = error.localizedDescription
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
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRecording, let start = self.recordingStartedAt else { return }
                self.recordingElapsed = Date().timeIntervalSince(start)
            }
        }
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
        error = nil
        Task.detached(priority: .userInitiated) {
            do {
                try LoquaraCoreBridge.downloadModel()
                await MainActor.run {
                    self.modelInstalled = true
                    self.isDownloading = false
                    self.notificationHaptic.notificationOccurred(.success)
                }
            } catch {
                await MainActor.run {
                    self.error = error.localizedDescription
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
