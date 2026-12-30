import Foundation

/// Runs blocking work off the main thread, one piece after another.
final class Worker: Sendable {
    private let queue: DispatchQueue

    init(_ name: String) {
        queue = DispatchQueue(label: "io.loquara.\(name)", qos: .userInitiated)
    }

    func run<Output: Sendable>(_ work: @escaping @Sendable () -> Output) async -> Output {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
