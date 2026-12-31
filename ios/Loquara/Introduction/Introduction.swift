import Foundation
import Observation

/// Where the user is in the introduction. Kept on the disk, because iOS closes the app when the user changes its
/// switches in Settings.
@MainActor
@Observable
final class Introduction {
    enum Step: String, CaseIterable {
        case welcome, languages, microphone, keyboard, button, trial
    }

    private static let stepKey = "introductionStep"
    private static let languagesKey = "introductionHasLanguages"

    /// Nil before the first step is over, and when the introduction is.
    private var kept: Step? {
        didSet { defaults.set(kept?.rawValue, forKey: Self.stepKey) }
    }

    /// Languages may be known from an older version, but nothing is downloaded before the user agrees.
    private(set) var hasChosenLanguages: Bool {
        didSet { defaults.set(hasChosenLanguages, forKey: Self.languagesKey) }
    }

    private let settings: SettingsStore
    private let defaults: UserDefaults
    /// False for steps that have nothing to ask on this phone.
    private let isNeeded: @MainActor (Step) -> Bool

    init(
        settings: SettingsStore,
        defaults: UserDefaults = .standard,
        isNeeded: @escaping @MainActor (Step) -> Bool
    ) {
        self.settings = settings
        self.defaults = defaults
        self.isNeeded = isNeeded
        kept = defaults.string(forKey: Self.stepKey).flatMap { Step(rawValue: $0) }
        hasChosenLanguages = defaults.bool(forKey: Self.languagesKey)
    }

    /// Nil when the introduction is over.
    var step: Step? { kept ?? (settings.value.onboarded ? nil : .welcome) }

    var allowsDownloads: Bool { settings.value.onboarded || hasChosenLanguages }

    func next() {
        guard let step else { return }
        guard let next = Step.allCases.first(where: { $0 > step && isNeeded($0) }) else { return finish() }
        kept = next
    }

    func back() {
        guard let step, let last = Step.allCases.last(where: { $0 < step && isNeeded($0) }) else { return }
        kept = last
    }

    func onLanguagesChosen() {
        hasChosenLanguages = true
    }

    func chooseLanguages() {
        kept = .languages
    }

    /// For those who want to see it once more.
    func restart() {
        kept = .welcome
    }

    func finish() {
        settings.update { $0.with(\.onboarded, true) }
        kept = nil
        hasChosenLanguages = false
    }
}

extension Introduction.Step: Comparable {
    static func < (one: Self, other: Self) -> Bool {
        allCases.firstIndex(of: one)! < allCases.firstIndex(of: other)!
    }
}

/// What the last step shows.
enum Trial: Equatable {
    /// The user skipped the languages.
    case noLanguage
    /// The model is still on its way.
    case waiting
    /// Only Settings can allow the microphone now.
    case refused
    case ready
    case speaking
    case writing
    case done

    init(
        _ state: DictationState,
        isStarting: Bool = false,
        isReady: Bool,
        hasLanguage: Bool,
        isRefused: Bool = false,
        earlierNote: Int64? = nil
    ) {
        if state.phase == .recording || isStarting {
            self = .speaking
        } else if state.phase == .transcribing {
            self = .writing
        } else if let note = state.lastNote, note.id != earlierNote {
            self = .done
        } else if !hasLanguage {
            self = .noLanguage
        } else if !isReady {
            self = .waiting
        } else {
            self = isRefused ? .refused : .ready
        }
    }
}

/// How long a download still takes, from how fast it was so far.
struct WaitEstimate {
    private static let patience: TimeInterval = 2

    private var start: (at: Date, done: Int64, total: Int64)?
    /// Nil until it can be told.
    private(set) var seconds: TimeInterval?

    mutating func follow(_ download: Download?, at now: Date) {
        guard case .running(let done, let total) = download else {
            self = WaitEstimate()
            return
        }
        guard let start, start.total == total, start.done <= done else {
            self = WaitEstimate()
            self.start = (now, done, total)
            return
        }
        let passed = now.timeIntervalSince(start.at)
        guard passed >= Self.patience, done > start.done else { return }
        seconds = Double(total - done) * passed / Double(done - start.done)
    }

    /// Nil for less than a minute.
    static func minutes(_ seconds: TimeInterval) -> Int? {
        seconds < 55 ? nil : Int((seconds / 60).rounded(.up))
    }
}
