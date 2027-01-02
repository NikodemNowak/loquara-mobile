import Foundation

/// A recording on disk: 16 kHz mono as 16-bit samples without a header, so whatever was written can be read
/// after a crash. One thread appends while others read.
final class Recording: @unchecked Sendable {
    static let sampleRate = 16_000
    /// Two minutes, 4 MB.
    private static let mostInMemory = 2 * 60 * sampleRate
    private static let triedAt = "io.loquara.triedAt"
    private static let newline = UInt8(ascii: "\n")

    let id: UUID
    let startedAt: Date
    private let lock = NSLock()
    private var file: URL
    private let descriptor: Int32
    private var written = 0
    /// What the disk had no room for.
    private var rest: [Int16] = []
    /// Nothing of it may appear on the disk again, unless it is undeleted.
    private var isDeleted = false
    /// Finished parts of the text, in order. They are in a journal next to the sound.
    private var finished: [TextPart]
    /// Where nothing was recognized.
    private var foreign: Foreign?
    /// Kept only while a foreign-language offer is open; deleted on the next start if killed.
    private var offered = false

    /// The languages in which nothing was recognized.
    private struct Foreign: Codable {
        var foreignTo: Set<String>
        var since: Date
    }

    private struct Offered: Codable {
        var isOffered: Bool
    }

    fileprivate init(file: URL, name: RecordingFolder.Name) {
        self.file = file
        id = name.id
        startedAt = name.startedAt
        finished = Self.readJournal(of: file)
        foreign = Self.readJournal(of: file).last
        let markers: [Offered] = Self.readJournal(of: file)
        offered = markers.contains { $0.isOffered }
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

    /// Neither the disk nor the memory set aside for that takes any more.
    var isFull: Bool { lock.withLock { rest.count >= Self.mostInMemory } }

    /// Makes the sound safe even when the battery dies.
    func sync() {
        if descriptor >= 0 { fsync(descriptor) }
    }

    var parts: [TextPart] { lock.withLock { finished } }

    /// The recognition need not hear again what is before the end of `part`.
    func add(_ part: TextPart) {
        lock.withLock {
            finished.append(part)
            if !isDeleted { writeJournal([part]) }
        }
        // It got further than the last time.
        rename { _ in 0 }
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
        lock.withLock {
            isDeleted = true
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: RecordingFolder.journal(of: file))
        }
    }

    /// Takes `delete()` back. The sound is still there: a deleted file lasts until it is closed.
    func undelete() {
        lock.withLock {
            guard descriptor >= 0 else { return }
            isDeleted = false
            RecordingFolder.create(file)
            let copy = open(file.path(percentEncoded: false), O_WRONLY)
            guard copy >= 0 else { return }
            defer { close(copy) }
            lseek(descriptor, 0, SEEK_SET)
            fcopyfile(descriptor, copy, nil, copyfile_flags_t(COPYFILE_DATA))
            if !finished.isEmpty { writeJournal(finished) }
            if let foreign { writeJournal([foreign]) }
            if offered { writeJournal([Offered(isOffered: true)]) }
        }
    }

    private func writeJournal<Entry: Encodable>(_ entries: [Entry]) {
        let journal = RecordingFolder.journal(of: file)
        let path = journal.path(percentEncoded: false)
        if !FileManager.default.fileExists(atPath: path) { RecordingFolder.create(journal) }
        let encoder = JSONEncoder()
        // A line that was cut off ends here, too.
        let lines = entries.compactMap { try? encoder.encode($0) }.reduce(Data()) { $0 + [Self.newline] + $1 }
        guard let handle = try? FileHandle(forWritingTo: journal) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: lines)
    }

    private static func readJournal<Entry: Decodable>(of file: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: RecordingFolder.journal(of: file)) else { return [] }
        return data.split(separator: newline).compactMap { try? JSONDecoder().decode(Entry.self, from: $0) }
    }

    /// Marks this recording as held only for a foreign-language offer, so a restart deletes it.
    func markOffered() {
        lock.withLock {
            guard !offered else { return }
            offered = true
            if !isDeleted { writeJournal([Offered(isOffered: true)]) }
        }
    }

    var isOffered: Bool { lock.withLock { offered } }

    /// Nothing was recognized. Another language may help.
    func setForeign(to languages: [String], now: Date = .now) {
        lock.withLock {
            let new = Foreign(foreignTo: (foreign?.foreignTo ?? []).union(languages), since: now)
            foreign = new
            if !isDeleted { writeJournal([new]) }
        }
        rename { _ in 0 }
    }

    /// Nobody added its language for so long.
    func isForgotten(now: Date) -> Bool {
        lock.withLock { foreign.map { now.timeIntervalSince($0.since) > RecordingFolder.foreignPatience } ?? false }
    }

    /// Nothing is given up. But a recording that ends the process again and again is tried only once a day, and one
    /// in which nothing was recognized only in other languages.
    func isWorthTrying(now: Date = .now, in languages: [String] = []) -> Bool {
        lock.withLock {
            if let foreign, foreign.foreignTo.isSuperset(of: languages) { return false }
            let attempts = RecordingFolder.Name(file)?.attempts ?? 0
            guard attempts >= RecordingFolder.maxAttempts else { return true }
            var triedAt: TimeInterval = 0
            getxattr(file.path(percentEncoded: false), Self.triedAt, &triedAt, MemoryLayout<TimeInterval>.size, 0, 0)
            return abs(now.timeIntervalSince1970 - triedAt) > RecordingFolder.patience
        }
    }

    /// Marks that a recognition begins. The mark stays if the recognition ends the process.
    func beginAttempt(now: Date = .now) {
        rename { $0 + 1 }
        lock.withLock {
            var time = now.timeIntervalSince1970
            setxattr(file.path(percentEncoded: false), Self.triedAt, &time, MemoryLayout<TimeInterval>.size, 0, 0)
        }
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
            guard !isDeleted else { return }
            let attempts = change(RecordingFolder.Name(file)?.attempts ?? 0)
            let name = RecordingFolder.Name(id: id, startedAt: startedAt, attempts: attempts)
            guard name.text != file.lastPathComponent else { return }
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
    /// Until it is tried again after that.
    static let patience: TimeInterval = 24 * 60 * 60
    /// For a recording in which nothing was recognized.
    static let foreignPatience: TimeInterval = 30 * 24 * 60 * 60
    /// Left for everything else on the phone.
    private static let reserve = 50_000_000
    private static let bytesPerMinute = 60 * 2 * Recording.sampleRate
    /// The keyboard may still be writing to a younger file.
    static let quietTime: TimeInterval = 10
    private static let shortest = Recording.sampleRate / 2
    /// At most the first minute is passed to `loquara_foreign_language`.
    static let maxForeignSamples = 60 * Recording.sampleRate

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

    /// How many minutes of sound still fit.
    @Sendable static func minutesLeft() -> Int {
        let values = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        // Not knowing it is no reason to stop.
        guard let free = values?.volumeAvailableCapacity, free > 0 else { return .max }
        return max(0, free - reserve) / bytesPerMinute
    }

    /// The same for all names that `file` may have.
    fileprivate static func journal(of file: URL) -> URL {
        let name = file.deletingPathExtension().lastPathComponent.split(separator: "_").prefix(2).joined(separator: "_")
        return file.deletingLastPathComponent().appending(path: name + ".journal")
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
        leftovers(now: now, excluding: active.map { [$0] } ?? [])
    }

    func leftovers(now: Date = .now, excluding active: Set<UUID>) -> [Recording] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))
        let recordings = (files ?? []).compactMap { file -> Recording? in
            let changedAt = try? file.resourceValues(forKeys: keys).contentModificationDate
            guard file.pathExtension == "pcm" else { return nil }
            guard let name = Name(file) else {
                guard now.timeIntervalSince(changedAt ?? .distantPast) >= Self.quietTime else { return nil }
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            guard !active.contains(name.id) else { return nil }
            // Delete offered recordings right away on the next launch, even before `quietTime`.
            if Self.isMarkedOffered(file) {
                try? FileManager.default.removeItem(at: file)
                try? FileManager.default.removeItem(at: Self.journal(of: file))
                return nil
            }
            guard now.timeIntervalSince(changedAt ?? .distantPast) >= Self.quietTime else { return nil }
            let recording = Recording(file: file, name: name)
            guard recording.count >= Self.shortest, !recording.isForgotten(now: now) else {
                recording.delete()
                return nil
            }
            return recording
        }
        deleteJournals(besides: files ?? [])
        return recordings.sorted { $0.startedAt < $1.startedAt }
    }

    private static func isMarkedOffered(_ file: URL) -> Bool {
        guard let data = try? Data(contentsOf: journal(of: file)) else { return false }
        return data.contains(Data("\"isOffered\":true".utf8))
    }

    /// Text without sound is left when the app ends while it deletes a recording.
    private func deleteJournals(besides files: [URL]) {
        let needed = Set(files.filter { $0.pathExtension == "pcm" }.map { Self.journal(of: $0).lastPathComponent })
        for file in files where file.pathExtension == "journal" && !needed.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Of all recordings here, also those still being written.
    var ids: [UUID] {
        let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        return (files ?? []).compactMap { Name($0)?.id }
    }

    /// Opens a specific recording by ID, e.g. one handed off from the keyboard.
    func find(id: UUID) -> Recording? {
        let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        for file in files ?? [] {
            guard let name = Name(file), name.id == id else { continue }
            return Recording(file: file, name: name)
        }
        return nil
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
