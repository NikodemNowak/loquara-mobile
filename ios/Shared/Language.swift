import Foundation

struct Language: Codable, Hashable, Identifiable {
    /// What the core calls the language.
    let code: String
    /// BCP 47 tag, for its display name.
    let tag: String
    /// The pack to download for it.
    let pack: String

    var id: String { code }

    func displayName(in locale: Locale = .current) -> String {
        let name = locale.localizedString(forIdentifier: tag) ?? tag
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    /// As written inside a sentence, lowercase first letter in Polish (keeping country names capitalized).
    func sentenceName(in locale: Locale = Language.appLocale) -> String {
        let name = displayName(in: locale)
        guard locale.language.languageCode?.identifier == "pl" else { return name }
        return name.prefix(1).lowercased(with: locale) + name.dropFirst()
    }

    /// The locale matching the app's active localization.
    static var appLocale: Locale {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? Locale.current.identifier)
    }

    /// The language's name in itself, e.g. "Deutsch".
    var nativeName: String { displayName(in: Locale(identifier: tag)) }

    /// For tight places such as the keyboard, e.g. "DE".
    var shortName: String { tag.prefix { $0 != "-" }.uppercased() }
}
