import Foundation
import notify

/// Carries the live signal without a shared file: iOS keeps 64 bits for the name of a Darwin notification, and
/// every process can read them.
final class SignalRelay: Sendable {
    /// How many levels fit beside their count.
    static let capacity: UInt32 = 4

    private let heartToken: Int32
    private let levelsToken: Int32

    init(name: String = "io.loquara.mobile.signal") {
        heartToken = Self.register(name + ".heart")
        levelsToken = Self.register(name + ".levels")
    }

    deinit {
        notify_cancel(heartToken)
        notify_cancel(levelsToken)
    }

    /// The bits of the time of the last sign of life.
    var heart: UInt64 {
        get { Self.state(of: heartToken) }
        set { notify_set_state(heartToken, newValue) }
    }

    var levelCount: UInt32 { UInt32(truncatingIfNeeded: Self.state(of: levelsToken)) }

    func add(_ levels: [Float]) {
        guard !levels.isEmpty else { return }
        var state = Self.state(of: levelsToken)
        for level in levels {
            let byte = level.isFinite ? UInt64((min(1, max(0, level)) * 255).rounded()) : 0
            let older = (state >> 32) << 8 & 0xFFFF_FFFF
            state = (older | byte) << 32 | UInt64(UInt32(truncatingIfNeeded: state) &+ 1)
        }
        notify_set_state(levelsToken, state)
    }

    /// The levels after the first `seen` ones, as far as they are still there. Counts them as seen.
    func levels(after seen: inout UInt32) -> [Float] {
        let state = Self.state(of: levelsToken)
        let count = UInt32(truncatingIfNeeded: state)
        let new = min(count &- seen, Self.capacity)
        seen = count
        return (0..<new).reversed().map { Float((state >> (32 + 8 * UInt64($0))) & 0xFF) / 255 }
    }

    private static func register(_ name: String) -> Int32 {
        var token: Int32 = 0
        notify_register_check(name, &token)
        return token
    }

    private static func state(of token: Int32) -> UInt64 {
        var state: UInt64 = 0
        notify_get_state(token, &state)
        return state
    }
}
