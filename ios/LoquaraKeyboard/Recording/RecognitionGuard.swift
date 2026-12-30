import Foundation

/// Decides whether this phone can recognize speech within the keyboard's small memory limit.
struct RecognitionGuard {
    /// Measured with the largest packs, with some room to spare.
    static let neededMemory = 30 * 1_048_576

    private static let key = "keyboardRecognitionInBuild"
    let defaults: UserDefaults
    var build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    var availableMemory: () -> Int? = { MemoryUse.available }

    /// False also after iOS once ended the keyboard while it was recognizing, until the app is updated.
    var isAllowed: Bool {
        defaults.string(forKey: Self.key) != build && availableMemory().map { $0 >= Self.neededMemory } ?? true
    }

    func begin() {
        defaults.set(build, forKey: Self.key)
    }

    /// Never reached if iOS ends the process first.
    func end() {
        defaults.removeObject(forKey: Self.key)
    }
}
