extension Haptics {
    /// The keyboard can be felt only with full access. Keys have a switch of their own.
    static func keyboard(
        _ player: HapticPlayer,
        model: KeyboardModel,
        hasFullAccess: @escaping () -> Bool
    ) -> Haptics {
        Haptics(
            player: player,
            isRecording: { [weak model] in model?.status.phase == .recording },
            allows: { [weak model] haptic in
                guard let model, hasFullAccess() else { return false }
                return haptic == .key ? model.settings.value.keyHaptics : model.settings.value.haptics
            }
        )
    }
}
