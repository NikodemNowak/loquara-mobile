#if DEBUG
    import ActivityKit
    import Foundation
    import Observation
    import QuartzCore

    /// Prepared states for screenshots: `-demo pageSettings`, `pageLanguages` and the other pages, `notes`,
    /// `recording`, `return`, `play`, `advice`, `paused`,
    /// `hours` and `rescued` of a long recording, `discarded`, `onboarding`, `activity` or `activity` with a later
    /// state as in `activityPaused`.
    @MainActor
    @Observable
    final class Demo {
        static let shared = UserDefaults.standard.string(forKey: "demo").map { Demo($0) }

        /// To the file of `-log`, as the system log of a simulator hides what NSLog writes.
        private static func log(_ line: String) {
            guard let path = UserDefaults.standard.string(forKey: "log") else { return }
            let url = URL(filePath: path)
            let earlier = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            try? (earlier + "\(Date.now.formatted(date: .omitted, time: .standard)) \(line)\n")
                .write(to: url, atomically: true, encoding: .utf8)
        }
        static let width: CGFloat? = UserDefaults.standard.string(forKey: "width").flatMap(Double.init).map {
            CGFloat($0)
        }

        private(set) var state = DictationState()
        private(set) var levels: [Float] = []
        private(set) var isReturning = false
        /// The screen shows what really happens instead of a prepared state.
        private(set) var isReal = false
        /// Typed into the search of languages.
        static let query = UserDefaults.standard.string(forKey: "query") ?? ""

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
            Self.log("demo \(name)")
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
            if name.hasPrefix("page") { return showPage(name) }
            try? await Task.sleep(for: .seconds(1.5))
            let start = Date.now
            state = DictationState(phase: .recording, startedAt: start)
            if name == "activityOpen" {
                let time = BackgroundTask("open")
                let activity = LiveActivity()
                await activity.start()
                try? await Task.sleep(for: .seconds(6))
                await activity.open()
                try? await Task.sleep(for: .seconds(15))
                return time.end()
            }
            if name.hasPrefix("activity") { return await showActivity(name) }
            if name == "discarded" {
                try? await Task.sleep(for: .seconds(2))
                state = DictationState(restorableUntil: .distantFuture)
                return
            }
            if name == "real" { return await runForReal() }
            if name == "notice" {
                state = DictationState()
                AppModel.shared.deletedNote = AppModel.shared.notes.notes.first
                return
            }
            if name.hasPrefix("foreign") {
                state = DictationState(foreignOffer: Self.offer(name))
                return
            }
            if name == "hours" || name == "rescued" { return await showHours(isOver: name == "rescued") }
            isReturning = name == "return"
            var arrivals = Array(zip(isReturning ? [12, 14, 16] : [2.0, 3.8, 5.6], Self.phrases))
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
            state = DictationState(lastNote: try? AppModel.shared.notes.add(note), isCopied: true)
        }

        private func showPage(_ name: String) {
            let app = AppModel.shared
            switch name {
            case "pageSettings": app.path = [.settings]
            case "pageVocabulary": app.path = [.settings, .vocabulary]
            case "pageKeyboard": app.path = [.settings, .keyboard]
            case "pageNotes": app.path = [.settings, .notes]
            case "pagePrivacy": app.path = [.settings, .privacy]
            case "pageAbout": app.path = [.settings, .about]
            default:
                app.path = [.settings, .languages]
                if name == "pageRemoved" { app.removeLanguage("en") }
                if name == "pageNoLanguage" { app.settings.update { $0.with(\.languages, []) } }
                // Really downloads, so that the row shows it.
                if name == "pageDownloading" { app.download(["de"]) }
            }
        }

        /// As much as somebody says in two hours, and still speaking.
        private func showHours(isOver: Bool) async {
            state.startedAt = .now - 2 * 60 * 60
            state.phrases = (0..<1_400).flatMap { _ in Self.phrases }
            state.minutesLeft = 24
            if isOver {
                let text = state.phrases.joined(separator: " ")
                let note = Note(text: text, createdAt: .now - 86_400, duration: 7_260, language: "pl")
                _ = try? AppModel.shared.notes.add(note)
                state = DictationState(hasRescued: true)
                return
            }
            var last = CACurrentMediaTime()
            var longest = 0.0
            for frame in 0..<1_200 {
                levels.append(Self.loudness(Double(frame) * 0.033))
                if frame % 60 == 0 { state.phrases.append(Self.phrases[frame / 60 % 3]) }
                try? await Task.sleep(for: .milliseconds(33))
                // How long the main thread was busy at most, once the text stands there.
                let now = CACurrentMediaTime()
                if frame > 60 { longest = max(longest, now - last) }
                last = now
                if frame % 60 == 59 { print("Demo: longest step \(Int(longest * 1_000)) ms") }
            }
        }

        private func showActivity(_ name: String) async {
            for old in Activity<DictationActivity>.activities { await old.end(nil, dismissalPolicy: .immediate) }
            let content: ActivityContent<DictationActivity.ContentState>
            if name.hasPrefix("activityForeign") {
                let offer = Self.offer("foreign" + name.dropFirst("activityForeign".count))
                content = LiveActivity().offerContent(offer, now: .now)
            } else {
                let state: DictationActivity.ContentState =
                    switch name {
                    case "activityPaused": .init(stage: .recording, isPaused: true)
                    case "activityTranscribing": .init(stage: .transcribing)
                    case "activityDone": .init(stage: .done, text: Self.notes[0], isCopied: true)
                    case "activityDiscarded": .init(stage: .discarded, text: localized("record_discarded"))
                    default: .init(stage: .recording)
                    }
                content = ActivityContent(state: state, staleDate: nil)
            }
            do {
                let activity = try Activity.request(
                    attributes: DictationActivity(startedAt: .now),
                    content: content
                )
                print("Demo activity requested for \(name): \(activity.id) state=\(activity.activityState)")
            } catch {
                print("Demo activity request failed for \(name): \(error)")
            }
        }

        /// A language offer in the state the name ends with, as in `foreignDownloading`.
        private static func offer(_ name: String) -> ForeignOffer {
            let code = name.hasSuffix("Long") ? "pt-BR" : "de"
            var offer = ForeignOffer(
                recordingID: UUID(),
                noteID: nil,
                createdAt: .now,
                duration: 6,
                code: code,
                languageName: Language(code: code, tag: code, pack: code).sentenceName(),
                downloadMB: 35
            )
            offer.percent = 42
            switch name {
            case "foreignDownloading": offer.step = .downloading
            case "foreignOffline": offer.step = .offline
            case "foreignReading": offer.step = .reading
            case "foreignResume":
                offer.step = .downloading
                offer.needsResume = true
            case "foreignFailed":
                offer.step = .failed
                offer.failure = localized("foreign_failed")
            case "foreignDone":
                offer.step = .done
                offer.text = "Guten Tag, wie geht es dir?"
            default: offer.step = .asking
            }
            return offer
        }

        /// From a German recording to the question, with the real engine and real packs. Someone taps the answer.
        private func runForReal() async {
            let app = AppModel.shared
            app.settings.update { $0.with(\.languages, ["en"]) }
            guard let path = UserDefaults.standard.string(forKey: "wav"),
                let file = try? Data(contentsOf: URL(filePath: path))
            else { return Self.log("no recording") }
            // 16 kHz mono with the usual header of 44 bytes.
            let samples = file.dropFirst(44).withUnsafeBytes { bytes in
                bytes.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
            }
            Self.log("\(samples.count) samples")
            app.packs.add(["en"])
            // Also waits for a download that the start of the app has begun.
            while !app.packs.isReady("en") {
                Self.log("download \(String(describing: app.packs.download(of: "en")))")
                try? await Task.sleep(for: .seconds(3))
            }
            let usable = await app.packs.usableLanguages()
            Self.log("usable \(usable)")
            isReal = true
            let sink = app.dictation.open(await app.packs.usableLanguages())
            app.dictation.onRecordingStarted()
            samples.withUnsafeBufferPointer(sink)
            app.dictation.onTranscribing()
            await app.dictation.finish()
            let state = app.dictation.state
            Self.log("heard \(state.lastNote?.text ?? "nothing"), error \(String(describing: state.error))")
            try? await Task.sleep(for: .seconds(20))
            Self.log("offer \(String(describing: app.dictation.state.foreignOffer))")
        }

        /// Something like syllables and pauses.
        private static func loudness(_ time: Double) -> Float {
            let syllables = pow(abs(sin(time * 8.3 + sin(time * 2.1) * 1.4)), 1.3)
            let phrase = 0.55 + 0.45 * sin(time * 3.7 - 0.8) * cos(time * 1.3)
            return Float(min(0.8, max(0.05, (0.3 + 0.7 * syllables) * (0.35 + 0.75 * phrase))))
        }
    }
#endif
