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
        /// There is only room for so many minutes more, or enough of it again when nil.
        case room(Int?)
        /// The recording cannot go on.
        case full(Ending)
    }

    /// Longer than any lecture, and 690 MB. iOS ends a Live Activity after eight hours.
    static let maxHours = 6
    static let maxSamples = maxHours * 60 * minute
    private static let minute = 60 * Recording.sampleRate
    /// How often the sound is made safe and the room for it is checked.
    private static let checkInterval = 5 * Recording.sampleRate
    private static let littleRoom = 30
    /// Seconds of sound that may wait in the memory, 64 KB each.
    private static let mostWaiting: Float = 5
    private static let maxFailures = 2
    /// Smaller pieces would cost more than they bring forward.
    private static let smallestPiece = Recording.sampleRate / 10
    private static let largestPiece = Recording.sampleRate

    let recording: Recording
    private let storage = DispatchQueue(label: "io.loquara.recording", qos: .userInitiated)
    private let recognition: Worker
    private let maxSamples: Int
    private let room: @Sendable () -> Int
    private let report: @Sendable (Event) -> Void

    private let lock = NSLock()
    private var isScheduled = false
    private var isCancelled = false

    // Only on `storage`.
    private var hasEnded = false
    private var isFull = false
    private var unchecked = 0
    private var minutesLeft: Int?
    private var meter = LevelMeter()
    private var silence = SilenceDetector()

    // Only on `recognition`.
    private var openStream: OpenStream
    private var stream: SpeechStream?
    private var failures = 0
    /// What was finished before the stream, whose own text begins after it.
    private var before: [TextPart] = []
    /// The first sample that the stream has not heard yet.
    private var position = 0
    private var phrases: [String] = []
    private var tentative = ""

    /// Gets the language of the text so far, nil at the beginning.
    typealias OpenStream = @Sendable (String?) throws -> SpeechStream

    /// `openStream` may take as long as loading a model. `room` tells how many minutes of sound still fit.
    /// `report` is called on background threads.
    init(
        recording: Recording,
        recognition: Worker,
        maxSamples: Int = Take.maxSamples,
        room: @escaping @Sendable () -> Int = RecordingFolder.minutesLeft,
        openStream: @escaping OpenStream,
        report: @escaping @Sendable (Event) -> Void = { _ in }
    ) {
        self.recording = recording
        self.recognition = recognition
        self.maxSamples = maxSamples
        self.room = room
        self.openStream = openStream
        self.report = report
        recognition.async { self.startOver() }
        scheduleRecognition()
    }

    /// Any thread; returns at once.
    func append(_ samples: UnsafeBufferPointer<Float>) {
        append(Array(samples))
    }

    func append(_ samples: [Float]) {
        storage.async { self.store(samples) }
    }

    /// Starts over with other languages. In a long recording that concerns only the last minutes.
    func reopen(_ openStream: @escaping OpenStream) {
        recognition.async {
            self.openStream = openStream
            self.startOver()
            self.report(.text(self.phrases, tentative: ""))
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
        unchecked += samples.count
        if unchecked >= Self.checkInterval { check() }
        if recording.count >= maxSamples {
            end(.limitReached)
        } else if recording.isFull {
            end(.diskFull)
        }
        scheduleRecognition()
    }

    private func check() {
        unchecked = 0
        recording.sync()
        // A short dictation still fits on a phone that is nearly full.
        guard recording.count >= Self.minute else { return }
        let room = room()
        let minutes = room <= Self.littleRoom ? room : nil
        if minutes != minutesLeft { report(.room(minutes)) }
        minutesLeft = minutes
        if room == 0, recording.count >= 10 * Self.minute { end(.diskFull) }
    }

    private func end(_ ending: Ending) {
        guard !isFull else { return }
        isFull = true
        report(.full(ending))
    }

    private func scheduleRecognition() {
        let isFirst = lock.withLock {
            defer { isScheduled = true }
            return !isScheduled
        }
        guard isFirst else { return }
        recognition.async {
            self.lock.withLock { self.isScheduled = false }
            guard self.failures < Self.maxFailures else { return }
            do {
                try self.advance(smallest: Self.smallestPiece)
            } catch {
                // The recording is safe, so the next sound or `finish` tries again.
                Logger.loquara.error("Live recognition stopped: \(error)")
                self.failures += 1
                self.startOver()
            }
        }
    }

    private func advance(smallest: Int) throws {
        while !lock.withLock({ isCancelled }) {
            let stream = try stream ?? openStream(before.last?.language)
            self.stream = stream
            let samples = recording.read(from: position, limit: Self.largestPiece)
            guard samples.count >= smallest else { return }
            position += samples.count
            var update = try stream.push(samples)
            show(update)
            if !samples.allSatisfy({ $0 == 0 }) { report(.advice(update.advice)) }
            // All that waits is in memory.
            while update.waiting > Self.mostWaiting, !lock.withLock({ isCancelled }) {
                usleep(20_000)
                update = try stream.push([])
                show(update)
            }
        }
        throw CancellationError()
    }

    private func show(_ update: StreamUpdate) {
        for part in update.parts {
            let end = (before.last?.end ?? 0) + part.end
            recording.add(TextPart(text: part.text, language: part.language, end: end, continues: part.continues))
            failures = 0
        }
        if !update.phrases.isEmpty || update.tentative != tentative {
            phrases += update.phrases
            tentative = update.tentative
            report(.text(phrases, tentative: tentative))
        }
    }

    private func complete() throws -> Transcript {
        defer { stream = nil }
        if failures < Self.maxFailures {
            do {
                return try completeStream()
            } catch {
                Logger.loquara.error("Recognition starts over: \(error)")
            }
        }
        startOver()
        return try completeStream()
    }

    private func completeStream() throws -> Transcript {
        try advance(smallest: 1)
        guard let stream else { throw CancellationError() }
        var transcript = try stream.finish()
        guard let last = before.last else { return transcript }
        let rest = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var joined = ""
        var continues = false
        for part in before + [TextPart(text: rest, language: transcript.language, end: 0)] where !part.text.isEmpty {
            if !joined.isEmpty { joined += continues ? " " : "\n\n" }
            joined += part.text
            continues = part.continues
        }
        transcript.text = joined
        if rest.isEmpty { transcript.language = last.language }
        return transcript
    }

    /// Goes back to the end of the last finished part.
    private func startOver() {
        stream = nil
        before = recording.parts
        position = before.last?.end ?? 0
        phrases = before.map(\.text)
        tentative = ""
    }
}
