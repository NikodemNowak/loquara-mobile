#if DEBUG
    import ActivityKit
    import Foundation
    import Observation

    /// Prepared states for screenshots: `-demo notes`, `recording`, `play`, `advice`, `paused`,
    /// `activity` or `onboarding`.
    @MainActor
    @Observable
    final class Demo {
        static let shared = UserDefaults.standard.string(forKey: "demo").map { Demo($0) }

        private(set) var state = DictationState()
        private(set) var levels: [Float] = []

        private static let isPolish = Bundle.main.preferredLocalizations.first == "pl"
        private static let phrases =
            isPolish
            ? ["Przełóż spotkanie na wtorek.", "Zapytaj Martę o próbki", "i weź ładowarkę do Łodzi."]
            : ["Move the meeting to Tuesday.", "Ask Marta about the samples", "and bring the charger to Boston."]
        private static let notes =
            isPolish
            ? [
                "Mleko owsiane, cytryny i coś ładnego dla Oli na urodziny",
                "Pomysł na warsztaty: każdy opisuje swoją kuchnię z zamkniętymi oczami",
                "Hydraulik będzie w czwartek po dziesiątej", "Oddać książki do biblioteki",
            ]
            : [
                "Oat milk, lemons and something nice for Olivia’s birthday",
                "Workshop idea: everyone describes their kitchen with their eyes closed",
                "The plumber comes on Thursday after ten", "Return the books to the library",
            ]

        private init(_ name: String) {
            Task { await run(name) }
        }

        private func prepare(isOnboarded: Bool) {
            let app = AppModel.shared
            app.settings.update {
                $0.with(\.languages, ["pl", "en"])
                    .with(\.vocabulary, ["Loquara", "Łódź"])
                    .with(\.onboarded, isOnboarded)
            }
            app.notes.deleteAll()
            for (index, text) in Self.notes.enumerated().reversed() {
                let age = index == 0 ? 60 : Double(index) * 5_000 + 86_400
                let trace = VoiceTrace(levels: (0..<100).map { Self.loudness(Double($0) * 0.05) })
                let day = Date.now.addingTimeInterval(-age)
                let note = Note(text: text, createdAt: day, duration: 6, language: "pl", trace: trace)
                _ = try? app.notes.add(note)
            }
        }

        private func run(_ name: String) async {
            prepare(isOnboarded: name != "onboarding")
            guard name != "notes", name != "onboarding" else { return }
            try? await Task.sleep(for: .seconds(1.5))
            let start = Date.now
            state = DictationState(phase: .recording, startedAt: start)
            if name == "activity" { return await showActivity() }
            var arrivals = Array(zip([2.0, 3.8, 5.6], Self.phrases))
            while name != "play" || -start.timeIntervalSinceNow < 7.4 {
                let time = -start.timeIntervalSinceNow
                levels.append(time < 5.8 || name != "play" ? Self.loudness(time) : 0)
                if let next = arrivals.first, time > next.0 {
                    state.phrases.append(next.1)
                    arrivals.removeFirst()
                }
                if name == "advice", time > 1 { state.advice = .tooQuiet }
                if name == "paused", time > 4 { state.isPaused = true }
                try? await Task.sleep(for: .milliseconds(60))
            }
            state.phase = .transcribing
            try? await Task.sleep(for: .milliseconds(200))
            let note = Note(text: TextPieces.join(Self.phrases), createdAt: .now, duration: 7, language: "pl")
            state = DictationState(lastNote: try? AppModel.shared.notes.add(note))
        }

        /// Every state of the Live Activity, one after another.
        private func showActivity() async {
            SharedState.group.defaults.set(UserDefaults.standard.string(forKey: "waveTrial"), forKey: "waveTrial")
            typealias Content = DictationActivity.ContentState
            let shown = try? Activity.request(
                attributes: DictationActivity(startedAt: .now),
                content: ActivityContent(state: Content(stage: .recording), staleDate: nil)
            )
            let later: [(TimeInterval, Content)] = [
                (50, Content(stage: .recording, isPaused: true)), (8, Content(stage: .transcribing)),
                (8, Content(stage: .done, text: Self.notes[0])),
            ]
            for (pause, state) in later {
                try? await Task.sleep(for: .seconds(pause))
                await shown?.update(ActivityContent(state: state, staleDate: nil))
            }
            try? await Task.sleep(for: .seconds(10))
            await shown?.end(nil, dismissalPolicy: .immediate)
        }

        /// Something like syllables and pauses.
        private static func loudness(_ time: Double) -> Float {
            let syllables = pow(abs(sin(time * 8.3 + sin(time * 2.1) * 1.4)), 1.3)
            let phrase = 0.55 + 0.45 * sin(time * 3.7 - 0.8) * cos(time * 1.3)
            return Float(min(0.8, max(0.05, (0.3 + 0.7 * syllables) * (0.35 + 0.75 * phrase))))
        }
    }
#endif
