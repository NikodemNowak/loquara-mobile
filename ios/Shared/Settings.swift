import Foundation

struct Settings: Codable, Equatable {
    /// Codes of the languages the user dictates in, in the order they were added.
    var languages: [String] = []
    /// The one to dictate in now, or nil to detect it among `languages`.
    var language: String?
    /// Names and terms to prefer when recognizing.
    var vocabulary: [String] = []
    var copyNotes = true
    var onboarded = false
    var microphone = MicrophoneChoice.automatic
    /// Only for text the keyboard inserts.
    var style = TextStyle.plain
    /// How long the app keeps the microphone open after a dictation from the keyboard, so that the next
    /// one starts without opening the app. 0 turns it off.
    var standbyMinutes = 5
    /// Taps for the hand while dictating and choosing.
    var haptics = true
    /// Off, as Apple's keyboard has it off and its choice cannot be read.
    var keyHaptics = false

    var detectsLanguage: Bool { language == nil && languages.count > 1 }

    /// Languages to pass to the recognizer.
    var activeLanguages: [String] { language.map { [$0] } ?? languages }

    func with<Value>(_ property: WritableKeyPath<Settings, Value>, _ value: Value) -> Settings {
        var copy = self
        copy[keyPath: property] = value
        return copy
    }

    func withLanguage(_ code: String) -> Settings {
        languages.contains(code) ? self : with(\.languages, languages + [code])
    }

    func withoutLanguage(_ code: String) -> Settings {
        with(\.languages, languages.filter { $0 != code }).with(\.language, language == code ? nil : language)
    }

    /// Cycles through detection and every language, for one-tap switching.
    func withNextLanguage() -> Settings {
        guard languages.count > 1 else { return self }
        let choices = [nil] + languages.map(Optional.some)
        let current = choices.firstIndex(of: language) ?? 0
        return with(\.language, choices[(current + 1) % choices.count])
    }

    func withTerm(_ raw: String) -> Settings {
        let term = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let isKnown = vocabulary.contains { $0.compare(term, options: .caseInsensitive) == .orderedSame }
        return term.isEmpty || isKnown ? self : with(\.vocabulary, vocabulary + [term])
    }

    func withoutTerm(_ term: String) -> Settings {
        with(\.vocabulary, vocabulary.filter { $0 != term })
    }
}

extension Settings {
    /// Keys missing from an older file get their default.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let languages = try values.decodeIfPresent([String].self, forKey: .languages) ?? []
        let language = try values.decodeIfPresent(String.self, forKey: .language)
        self.init(
            languages: languages,
            language: language.flatMap { languages.contains($0) ? $0 : nil },
            vocabulary: try values.decodeIfPresent([String].self, forKey: .vocabulary) ?? [],
            copyNotes: try values.decodeIfPresent(Bool.self, forKey: .copyNotes) ?? true,
            onboarded: try values.decodeIfPresent(Bool.self, forKey: .onboarded) ?? false,
            microphone: try values.decodeIfPresent(MicrophoneChoice.self, forKey: .microphone) ?? .automatic,
            style: try values.decodeIfPresent(TextStyle.self, forKey: .style) ?? .plain,
            standbyMinutes: try values.decodeIfPresent(Int.self, forKey: .standbyMinutes) ?? 5,
            haptics: try values.decodeIfPresent(Bool.self, forKey: .haptics) ?? true,
            keyHaptics: try values.decodeIfPresent(Bool.self, forKey: .keyHaptics) ?? false
        )
    }
}
