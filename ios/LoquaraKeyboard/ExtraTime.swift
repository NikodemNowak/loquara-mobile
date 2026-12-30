import Foundation

/// Keeps a keyboard that left the screen from being suspended, for some seconds or until `end()`.
final class ExtraTime: Sendable {
    private let done = DispatchSemaphore(value: 0)

    init(_ reason: String) {
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { [done] isExpired in
            if isExpired {
                done.signal()
            } else {
                done.wait()
            }
        }
    }

    func end() {
        done.signal()
    }
}
