import Foundation

/// A recording on disk: 16 kHz mono as 16-bit samples without a header, so whatever was written can be read
/// after a crash. One thread appends while others read.
final class Recording: @unchecked Sendable {
    static let sampleRate = 16_000

    let id: UUID
    let startedAt: Date
    private let lock = NSLock()
    private var file: URL
    private let descriptor: Int32
    private var written = 0
    /// What the disk had no room for.
    private var rest: [Int16] = []

    fileprivate init(file: URL, name: RecordingFolder.Name) {
        self.file = file
        id = name.id
        startedAt = name.startedAt
        descriptor = open(file.path(percentEncoded: false), O_RDWR)
        if descriptor >= 0 { written = Int(lseek(descriptor, 0, SEEK_END)) / MemoryLayout<Int16>.size }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    var count: Int { lock.withLock { written + rest.count } }

    var duration: TimeInterval { Double(count) / Double(Self.sampleRate) }

    /// Roughly when the user stopped speaking.
    var lastWrittenAt: Date? {
        var status = stat()
        guard descriptor >= 0, fstat(descriptor, &status) == 0 else { return nil }
        let time = status.st_mtimespec
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)
    }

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

    /// Takes `delete()` back. The sound is still there: a deleted file lasts until it is closed.
    func undelete() {
        lock.withLock {
            guard descriptor >= 0 else { return }
            RecordingFolder.create(file)
            let copy = open(file.path(percentEncoded: false), O_WRONLY)
            guard copy >= 0 else { return }
            defer { close(copy) }
            lseek(descriptor, 0, SEEK_SET)
            fcopyfile(descriptor, copy, nil, copyfile_flags_t(COPYFILE_DATA))
        }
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
            let name = RecordingFolder.Name(id: id, startedAt: startedAt, attempts: attempts)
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
    static let quietTime: TimeInterval = 10
    private static let shortest = Recording.sampleRate / 2

    let url: URL

    func begin(id: UUID = UUID(), now: Date = .now) -> Recording {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var folder = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let name = Name(id: id, startedAt: now, attempts: 0)
        let file = url.appending(path: name.text)
        Self.create(file)
        return Recording(file: file, name: name)
    }

    fileprivate static func create(_ file: URL) {
        // Recording goes on while the phone is locked.
        let attributes = [FileAttributeKey.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        FileManager.default.createFile(
            atPath: file.path(percentEncoded: false),
            contents: nil,
            attributes: attributes
        )
    }

    /// Oldest first. Deletes those with nothing to recognize or an unknown name, so that no sound stays
    /// behind unseen.
    func leftovers(now: Date = .now, except active: UUID? = nil) -> [Recording] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))
        let recordings = (files ?? []).compactMap { file -> Recording? in
            let changedAt = try? file.resourceValues(forKeys: keys).contentModificationDate
            guard file.pathExtension == "pcm" else { return nil }
            guard now.timeIntervalSince(changedAt ?? .distantPast) >= Self.quietTime else { return nil }
            guard let name = Name(file) else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            guard name.id != active else { return nil }
            let recording = Recording(file: file, name: name)
            guard name.attempts < Self.maxAttempts, recording.count >= Self.shortest else {
                recording.delete()
                return nil
            }
            return recording
        }
        return recordings.sorted { $0.startedAt < $1.startedAt }
    }

    /// Of all recordings here, also those still being written.
    var ids: [UUID] {
        let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        return (files ?? []).compactMap { Name($0)?.id }
    }

    /// `<milliseconds since 1970>_<id>_<attempts>.pcm`
    fileprivate struct Name {
        let id: UUID
        let startedAt: Date
        let attempts: Int

        var text: String {
            "\(Int64((startedAt.timeIntervalSince1970 * 1000).rounded()))_\(id.uuidString)_\(attempts).pcm"
        }

        init(id: UUID, startedAt: Date, attempts: Int) {
            self.id = id
            self.startedAt = startedAt
            self.attempts = attempts
        }

        init?(_ file: URL) {
            let parts = file.deletingPathExtension().lastPathComponent.split(separator: "_").map(String.init)
            guard
                file.pathExtension == "pcm",
                parts.count == 3,
                let milliseconds = Int64(parts[0]),
                let id = UUID(uuidString: parts[1]),
                let attempts = Int(parts[2])
            else { return nil }
            self.id = id
            startedAt = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            self.attempts = attempts
        }
    }
}
