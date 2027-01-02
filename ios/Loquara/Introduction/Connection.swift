import Foundation
import Network

/// Tells when there is a way to the internet.
final class Connection {
    /// The first requests on a new connection may still fail.
    private static let settling: Duration = .seconds(2)
    private let monitor = NWPathMonitor()

    /// Mobile data or a hotspot, where a download may cost money.
    var isMetered: Bool { monitor.currentPath.isExpensive }

    func watch(onReturn: @escaping @MainActor @Sendable () -> Void) {
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                try? await Task.sleep(for: Self.settling)
                onReturn()
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }
}
