import UIKit

/// Everything the hand is told, by the app and the keyboard alike. The list is closed: a new place takes one of
/// these or none.
enum Haptic: Equatable {
    /// The first sound has arrived.
    case listening
    case ended
    /// The note is there, or the text is in its field.
    case written
    case failed
    case discarded
    case restored
    /// Rare: a new language is ready and the text was corrected.
    case achieved
    /// The cursor moved, or a choice changed.
    case step
    case key
}

@MainActor
protocol HapticPlayer: AnyObject {
    func prepare()
    func play(_ haptic: Haptic)
}

/// The rules every surface follows. Each surface has its own, and only the one the user is on plays.
@MainActor
final class Haptics {
    /// Between `ended` and `written`, so that the two are felt apart.
    static let gap: Duration = .milliseconds(180)

    private let player: HapticPlayer
    private let isRecording: () -> Bool
    private let allows: (Haptic) -> Bool
    private var endedAt: ContinuousClock.Instant?
    /// A `written` that waits for the gap.
    private(set) var pending: Task<Void, Never>?

    init(player: HapticPlayer, isRecording: @escaping () -> Bool, allows: @escaping (Haptic) -> Bool) {
        self.player = player
        self.isRecording = isRecording
        self.allows = allows
    }

    /// Before something that will soon be felt.
    func prepare() {
        if allows(.listening) { player.prepare() }
    }

    func play(_ haptic: Haptic) {
        // The microphone hears vibration, so between the first tap and the last there is nothing.
        if isRecording(), ![.listening, .ended, .failed, .discarded].contains(haptic) { return }
        guard allows(haptic) else { return }
        pending?.cancel()
        pending = nil
        if haptic == .ended { endedAt = .now }
        if haptic == .written, let endedAt, ContinuousClock.now - endedAt < Self.gap {
            pending = Task { [player] in
                try? await Task.sleep(until: endedAt + Self.gap, clock: .continuous)
                if !Task.isCancelled { player.play(.written) }
            }
        } else {
            player.play(haptic)
        }
    }
}

/// The starting values, to be tuned in the hand.
@MainActor
final class SystemHaptics: HapticPlayer {
    private lazy var medium = UIImpactFeedbackGenerator(style: .medium)
    private lazy var light = UIImpactFeedbackGenerator(style: .light)
    private lazy var soft = UIImpactFeedbackGenerator(style: .soft)
    private lazy var notification = UINotificationFeedbackGenerator()
    private lazy var selection = UISelectionFeedbackGenerator()

    func prepare() {
        medium.prepare()
    }

    func play(_ haptic: Haptic) {
        switch haptic {
        case .listening: medium.impactOccurred(intensity: 1)
        case .ended, .restored: light.impactOccurred(intensity: 0.8)
        case .written: light.impactOccurred(intensity: 0.45)
        case .failed: notification.notificationOccurred(.warning)
        case .discarded: soft.impactOccurred(intensity: 0.7)
        case .achieved: notification.notificationOccurred(.success)
        case .step: selection.selectionChanged()
        case .key: light.impactOccurred(intensity: 0.4)
        }
    }
}
