import Foundation

/// Decides when a headset hears so badly that the phone should go on recording, once per dictation.
struct AdviceWatch {
    private static let patienceWithSilence: TimeInterval = 1
    private static let patience: TimeInterval = 5

    private var troubleSince: Date?
    private var isSilent = false
    private var hasSwitched = false

    /// Call for every new sound.
    mutating func shouldSwitch(_ advice: SoundAdvice?, now: Date) -> Bool {
        guard !hasSwitched, let advice else {
            troubleSince = nil
            return false
        }
        if troubleSince == nil || isSilent != (advice == .silent) { troubleSince = now }
        isSilent = advice == .silent
        let patience = isSilent ? Self.patienceWithSilence : Self.patience
        hasSwitched = now.timeIntervalSince(troubleSince ?? now) >= patience
        return hasSwitched
    }
}
