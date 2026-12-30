import Foundation

enum MicrophoneEvent: Equatable {
    case started
    /// 16 kHz mono, about 30 times a second.
    case samples([Float])
    /// The microphone is off, although nobody asked for that.
    case stopped(reason: String)
}

@MainActor
protocol KeyboardMicrophone: AnyObject {
    var onEvent: (MicrophoneEvent) -> Void { get set }

    func start()
    func stop()
}

extension MicrophoneEvent {
    static let requestedStop = "requested"

    /// Nil for what needs no reaction.
    init?(message: Any) {
        guard let message = message as? [String: String] else { return nil }
        if let samples = message["samples"].flatMap({ Data(base64Encoded: $0) }) {
            self = .samples(
                samples.withUnsafeBytes { bytes in
                    bytes.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32_768 }
                }
            )
            return
        }
        switch message["event"] {
        case "started":
            self = .started
        case "stopped" where message["reason"] != Self.requestedStop:
            self = .stopped(reason: message["reason"] ?? "")
        default:
            return nil
        }
    }
}
