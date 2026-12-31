import Foundation
import os

/// One dictation while it is recorded: keeps the sound safe on disk and recognizes it at the same time.
///
/// Samples go to the disk first. The recognizer reads them from there at its own pace, so a slow one only
/// falls behind, and memory stays the same however long somebody speaks.
final class Take: @unchecked Sendable {
    enum Event: Sendable {
        case levels([Float])
        /// Everything recognized so far, and what may still change after it.
        case text([String], tentative: String)
        case advice(SoundAdvice?)
        /// The recording is as long as it can be.
        case full
    }

    static let maxSamples = Recording.sampleRate * 60 * 60
    /// Smaller pieces would cost more than they bring forward.
    private static let smallestPiece = Recording.sampleRate / 10
    private static let largestPiece = Recording.sampleRate

    let recording: Recording
    private let storage = DispatchQueue(label: "io.loquara.recording", qos: .userInitiated)
    private let recognition: Worker
    private let maxSamples: Int
    private let report: @Sendable (Event) -> Void

    private let lock = NSLock()
    private var isScheduled = false
    private var isCancelled = false

    // Only on `storage`.
    private var hasEnded = false
    private var isFull = false
    private var meter = LevelMeter()
    private var silence = SilenceDetector()

    // Only on `recognition`.
    private var openStream: @Sendable () throws -> SpeechStream
    private var stream: SpeechStream?
    private var hasFailed = false
    private var position = 0
    private var phrases: [String] = []
    private var tentative = ""

    /// `openStream` may take as long as loading a model. `report` is called on background threads.
    init(
        recording: Recording,
        recognition: Worker,
        maxSamples: Int = Take.maxSamples,
        openStream: @escaping @Sendable () throws -> SpeechStream,
        report: @escaping @Sendable (Event) -> Void = { _ in }
    ) {
        self.recording = recording
        self.recognition = recognition
        self.maxSamples = maxSamples
        self.openStream = openStream
        self.report = report
        scheduleRecognition()
    }

    /// Any thread; returns at once.
    func append(_ samples: UnsafeBufferPointer<Float>) {
        append(Array(samples))
    }

    func append(_ samples: [Float]) {
        storage.async { self.store(samples) }
    }

    /// Starts over with other languages.
    func reopen(_ openStream: @escaping @Sendable () throws -> SpeechStream) {
        recognition.async {
            self.openStream = openStream
            self.startOver()
            self.report(.text([], tentative: ""))
        }
        scheduleRecognition()
    }

    /// Nothing is recorded any more. Returns what was said, which is quick when recognition kept up.
    func finish() async throws -> Transcript {
        await withCheckedContinuation { continuation in
            storage.async {
                self.hasEnded = true
                continuation.resume()
            }
        }
        return try await recognition.run { Result { try self.complete() } }.get()
    }

    func discard() {
        cancel()
        recording.delete()
    }

    /// Nothing is recorded any more, and no file is left that could come back after a crash. The sound lasts as
    /// long as this take, so `restore()` can still bring it back.
    func hold() {
        storage.async { self.hasEnded = true }
        recording.delete()
    }

    /// Makes the recording as safe as it was before `hold()`. `finish()` waits for that.
    func restore() {
        storage.async { self.recording.undelete() }
    }

    /// Stops recognizing and keeps the recording.
    func cancel() {
        lock.withLock { isCancelled = true }
        storage.async { self.hasEnded = true }
        recognition.async { self.stream = nil }
    }

    private func store(_ samples: [Float]) {
        guard !hasEnded, !isFull else { return }
        let samples = Array(samples.prefix(maxSamples - recording.count))
        recording.append(samples)
        let levels = meter.measure(samples)
        if !levels.isEmpty { report(.levels(levels)) }
        let wasSilent = silence.isSilent
        silence.hear(samples)
        if silence.isSilent != wasSilent { report(.advice(silence.isSilent ? .silent : nil)) }
        if recording.count >= maxSamples {
            isFull = true
            report(.full)
        }
        scheduleRecognition()
    }

    private func scheduleRecognition() {
        let isFirst = lock.withLock {
            defer { isScheduled = true }
            return !isScheduled
        }
        guard isFirst else { return }
        recognition.async {
            self.lock.withLock { self.isScheduled = false }
            guard !self.hasFailed else { return }
            do {
                try self.advance(smallest: Self.smallestPiece)
            } catch {
                // The recording is safe, so `finish` tries again.
                Logger.loquara.error("Live recognition stopped: \(error)")
                self.hasFailed = true
            }
        }
    }

    private func advance(smallest: Int) throws {
        while !lock.withLock({ isCancelled }) {
            let stream = try stream ?? openStream()
            self.stream = stream
            let samples = recording.read(from: position, limit: Self.largestPiece)
            guard samples.count >= smallest else { return }
            position += samples.count
            let update = try stream.push(samples)
            if !update.phrases.isEmpty || update.tentative != tentative {
                phrases += update.phrases
                tentative = update.tentative
                report(.text(phrases, tentative: tentative))
            }
            if !samples.allSatisfy({ $0 == 0 }) { report(.advice(update.advice)) }
        }
        throw CancellationError()
    }

    private func complete() throws -> Transcript {
        defer { stream = nil }
        if !hasFailed {
            do {
                try advance(smallest: 1)
                if let stream { return try stream.finish() }
            } catch {
                Logger.loquara.error("Recognition starts over: \(error)")
            }
        }
        startOver()
        try advance(smallest: 1)
        guard let stream else { throw CancellationError() }
        return try stream.finish()
    }

    private func startOver() {
        stream = nil
        position = 0
        phrases = []
        tentative = ""
        hasFailed = false
    }
}
