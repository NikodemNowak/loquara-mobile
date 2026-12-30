import Foundation
import os

/// What changes too often for UserDefaults: how loud the app hears the user, and that the app still lives.
/// A few bytes of a file that the app and the keyboard both have in memory.
final class LiveSignal: @unchecked Sendable {
    static let group = LiveSignal(file: AppGroup.container.appending(path: "signal"))

    /// Without a sign of life for this long the app was closed or suspended.
    static let patience: TimeInterval = 3
    private static let capacity = 64
    private static let countOffset = 8
    private static let levelsOffset = 16
    private static let size = levelsOffset + capacity * MemoryLayout<Float>.size

    private let memory: UnsafeMutableRawPointer
    private let lock = NSLock()
    private var heart: DispatchSourceTimer?

    init(file: URL) {
        let path = file.path(percentEncoded: false)
        let descriptor = open(path, O_RDWR | O_CREAT, 0o600)
        defer { if descriptor >= 0 { close(descriptor) } }
        var mapped: UnsafeMutableRawPointer?
        if descriptor >= 0, ftruncate(descriptor, off_t(Self.size)) == 0 {
            mapped = mmap(nil, Self.size, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
        }
        if let mapped, mapped != MAP_FAILED {
            memory = mapped
        } else {
            Logger.loquara.error("The live signal does not reach the other process")
            memory = .allocate(byteCount: Self.size, alignment: 8)
            memory.initializeMemory(as: UInt8.self, repeating: 0, count: Self.size)
        }
    }

    var isAlive: Bool { isAlive(at: .now) }

    func isAlive(at now: Date) -> Bool {
        abs(now.timeIntervalSince1970 - memory.load(as: Double.self)) < Self.patience
    }

    func startBeating() {
        lock.withLock {
            guard heart == nil else { return }
            beat()
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in self?.beat() }
            timer.resume()
            heart = timer
        }
    }

    func stopBeating() {
        lock.withLock {
            heart?.cancel()
            heart = nil
        }
    }

    func beat(at now: Date = .now) {
        memory.storeBytes(of: now.timeIntervalSince1970, as: Double.self)
    }

    /// How many levels were ever added.
    var levelCount: UInt32 { memory.load(fromByteOffset: Self.countOffset, as: UInt32.self) }

    /// Call from one thread.
    func add(_ levels: [Float]) {
        var count = levelCount
        for level in levels {
            memory.storeBytes(of: level, toByteOffset: Self.offset(of: count), as: Float.self)
            count &+= 1
        }
        memory.storeBytes(of: count, toByteOffset: Self.countOffset, as: UInt32.self)
    }

    /// The levels after the first `seen` ones, as far as they are still there.
    func levels(after seen: UInt32) -> [Float] {
        let count = levelCount
        let new = min(count &- seen, UInt32(Self.capacity))
        return (0..<new).map { memory.load(fromByteOffset: Self.offset(of: count &- new &+ $0), as: Float.self) }
    }

    private static func offset(of index: UInt32) -> Int {
        levelsOffset + Int(index % UInt32(capacity)) * MemoryLayout<Float>.size
    }
}
