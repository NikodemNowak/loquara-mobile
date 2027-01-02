import Foundation

/// A text from i18n/*.json. Arguments follow the order of the placeholders in English. `language` is for the
/// widget, which the system may run in another language than the app.
func localized(_ key: String, _ arguments: String..., in language: String? = nil) -> String {
    let path = language.flatMap { Bundle.main.path(forResource: $0, ofType: "lproj") }
    let bundle = path.flatMap(Bundle.init(path:)) ?? .main
    let text = bundle.localizedString(forKey: key, value: nil, table: nil)
    return arguments.isEmpty ? text : String(format: text, arguments: arguments.map { $0 as CVarArg })
}
