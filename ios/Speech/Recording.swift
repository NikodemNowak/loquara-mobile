import Foundation

/// A recording on disk: 16 kHz mono as 16-bit samples without a header, so whatever was written can be read
/// after a crash. One thread appends while others read.
final class Recording: @unchecked Sendable {
    static let sampleRate = 16_000

    let startedAt: Date
    private let lock = NSLock()
    private var file: URL
    private let descriptor: Int32
    private var written = 0
    /// What the disk had no room for.
    private var rest: [Int16] = []

    fileprivate init(file: URL, startedAt: Date) {
        self.file = file
        self.startedAt = startedAt
        descriptor = open(file.path(percentEncoded: false), O_RDWR)
        if descriptor >= 0 { written = Int(lseek(descriptor, 0, SEEK_END)) / MemoryLayout<Int16>.size }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    var count: Int { lock.withLock { written + rest.count } }

    var duration: TimeInterval { Double(count) / Double(Self.sampleRate) }

    func append(_ samples: [Float]) {
        let integers = samples.map { Int16(max(-1, min(1, $0)) * 32_767) }
        lock.withLock {
            // Once something stayed in memory the rest has to follow it there, to stay in order.
            if !rest.isEmpty || !write(integers) { rest += integers }
        }
    }

    /// Fewer than `limit` samples at the end, none once everything is read.
    func read(from start: Int, limit: Int) -> [Float] {
        lock.withLock {
            guard start < written else { return rest.dropFirst(start - written).prefix(limit).map(Self.toFloat) }
            var samples = [Int16](repeating: 0, count: min(limit, written - start))
            let size = MemoryLayout<Int16>.size
            let bytes = pread(descriptor, &samples, samples.count * size, off_t(start * size))
            return samples.prefix(max(0, bytes) / size).map(Self.toFloat)
        }
    }

    func delete() {
        lock.withLock { try? FileManager.default.removeItem(at: file) }
    }

    /// Marks that a recognition begins. The mark stays if the recognition ends the process.
    func beginAttempt() {
        rename { $0 + 1 }
    }

    /// Takes the mark back: the recognition did not get to its end for another reason.
    func cancelAttempt() {
        rename { max(0, $0 - 1) }
    }

    private func write(_ samples: [Int16]) -> Bool {
        guard descriptor >= 0 else { return false }
        let size = MemoryLayout<Int16>.size
        let bytes = pwrite(descriptor, samples, samples.count * size, off_t(written * size))
        guard bytes == samples.count * size else { return false }
        written += samples.count
        return true
    }

    private func rename(_ change: (Int) -> Int) {
        lock.withLock {
            let attempts = change(RecordingFolder.Name(file)?.attempts ?? 0)
            let name = RecordingFolder.Name(startedAt: startedAt, attempts: attempts)
            let renamed = file.deletingLastPathComponent().appending(path: name.text)
            if rename(file, to: renamed) { file = renamed }
        }
    }

    private func rename(_ old: URL, to new: URL) -> Bool {
        (try? FileManager.default.moveItem(at: old, to: new)) != nil
    }

    private static func toFloat(_ sample: Int16) -> Float { Float(sample) / 32_768 }
}

/// Recordings that are not a note yet. They leave this folder when their note is saved or discarded, so what
/// is found here at launch was cut off by a crash.
struct RecordingFolder {
    static let app = RecordingFolder(url: .applicationSupportDirectory.appending(path: "recordings"))
    static let keyboard = RecordingFolder(url: AppGroup.container.appending(path: "recordings"))

    /// A recording that keeps ending the process would end it at every launch.
    static let maxAttempts = 2
    /// The keyboard may still be writing to a younger file.
    private static let quietTime: TimeInterval = 10
    private static let shortest = Recording.sampleRate / 2

    let url: URL

    func begin(now: Date = .now) -> Recording {
        let manager = FileManager.default
        try? manager.createDirectory(at: url, withIntermediateDirectories: true)
        var folder = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let file = url.appending(path: Name(startedAt: now, attempts: 0).text)
        // Recording goes on while the phone is locked.
        let attributes = [FileAttributeKey.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        manager.createFile(atPath: file.path(percentEncoded: false), contents: nil, attributes: attributes)
        return Recording(file: file, startedAt: now)
    }

    /// Oldest first. Deletes those with nothing to recognize.
    func leftovers(now: Date = .now) -> [Recording] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))
        let recordings = (files ?? []).compactMap { file -> Recording? in
            let changedAt = try? file.resourceValues(forKeys: keys).contentModificationDate
            guard let name = Name(file), now.timeIntervalSince(changedAt ?? now) >= Self.quietTime else { return nil }
            let recording = Recording(file: file, startedAt: name.startedAt)
            guard name.attempts < Self.maxAttempts, recording.count >= Self.shortest else {
                recording.delete()
                return nil
            }
            return recording
        }
        return recordings.sorted { $0.startedAt < $1.startedAt }
    }

    /// `<milliseconds since 1970>-<attempts>.pcm`
    fileprivate struct Name {
        let startedAt: Date
        let attempts: Int

        var text: String { "\(Int64((startedAt.timeIntervalSince1970 * 1000).rounded()))-\(attempts).pcm" }

        init(startedAt: Date, attempts: Int) {
            self.startedAt = startedAt
            self.attempts = attempts
        }

        init?(_ file: URL) {
            let parts = file.deletingPathExtension().lastPathComponent.split(separator: "-").compactMap { Int64($0) }
            guard file.pathExtension == "pcm", parts.count == 2 else { return nil }
            startedAt = Date(timeIntervalSince1970: Double(parts[0]) / 1000)
            attempts = Int(parts[1])
        }
    }
}
