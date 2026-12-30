import Foundation

extension TextStyle {
    private static let fullStops: [Character] = [".", "。"]

    func apply(to text: String) -> String {
        switch self {
        case .plain:
            return text
        case .message:
            // Three dots are not a full stop.
            guard let last = text.last, Self.fullStops.contains(last), text.dropLast().last != last else { return text }
            return String(text.dropLast())
        case .list:
            var sentences: [String] = []
            text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
                let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !sentence.isEmpty { sentences.append("- " + sentence) }
            }
            return sentences.joined(separator: "\n")
        }
    }

    /// The styled text with what has to separate it from the character before.
    func insertion(of text: String, after previous: Character?) -> String {
        let styled = apply(to: text)
        guard let previous else { return styled }
        if self == .list { return previous.isNewline ? styled : "\n" + styled }
        return previous.isWhitespace ? styled : " " + styled
    }
}
