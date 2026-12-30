import Foundation

/// A text from i18n/*.json. Arguments follow the order of the placeholders in English.
func localized(_ key: String, _ arguments: String...) -> String {
    let text = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    return arguments.isEmpty ? text : String(format: text, arguments: arguments.map { $0 as CVarArg })
}
