import CoreText
import UIKit

/// The words of one phrase that share a row. They arrive together.
struct TextPiece: Identifiable, Equatable {
    /// Where it begins in the whole text.
    let id: Int
    /// Its number.
    let phrase: Int
    /// Counts the rows of the phrase.
    let row: Int
    let text: String
    let frame: CGRect
}

/// Breaks phrases into rows that never move when more phrases follow.
struct TextPieces: Equatable {
    private(set) var pieces: [TextPiece] = []
    private(set) var height: CGFloat = 0

    static func join(_ phrases: [String]) -> String {
        phrases.reduce(into: "") { text, phrase in
            let isApart = (text.last?.isWhitespace ?? true) || (phrase.first?.isWhitespace ?? true)
            text += isApart ? phrase : " " + phrase
        }
    }

    init(_ phrases: [String], font: UIFont, width: CGFloat, maximumRows: Int = .max) {
        guard width > 0 else { return }
        var ranges: [Range<Int>] = []
        var joined = ""
        for phrase in phrases {
            joined = Self.join([joined, phrase])
            ranges.append(joined.utf16.count - phrase.utf16.count..<joined.utf16.count)
        }
        let text = joined as NSString
        let attributed = NSAttributedString(string: joined, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let rowHeight = (font.pointSize * 1.3).rounded(.up)
        var rows = Array(repeating: 0, count: phrases.count)
        var start = 0
        var row = 0
        while start < text.length, row < maximumRows {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            for (phrase, range) in ranges.enumerated() where range.overlaps(start..<start + count) {
                let part = Self.trimmed(range.clamped(to: start..<start + count), in: text)
                guard !part.isEmpty else { continue }
                let ends = [part.lowerBound, part.upperBound].map { CTLineGetOffsetForStringIndex(line, $0, nil) }
                pieces.append(
                    TextPiece(
                        id: part.lowerBound,
                        phrase: phrase,
                        row: rows[phrase],
                        text: text.substring(with: NSRange(part)),
                        frame: CGRect(
                            x: min(ends[0], ends[1]),
                            y: CGFloat(row) * rowHeight + (rowHeight - font.lineHeight) / 2,
                            width: abs(ends[1] - ends[0]),
                            height: font.lineHeight
                        )
                    )
                )
                rows[phrase] += 1
            }
            start += count
            row += 1
        }
        height = CGFloat(row) * rowHeight
    }

    private static func trimmed(_ range: Range<Int>, in text: NSString) -> Range<Int> {
        let isSpace = { (index: Int) in
            UnicodeScalar(text.character(at: index)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
        }
        var (lower, upper) = (range.lowerBound, range.upperBound)
        while lower < upper, isSpace(lower) { lower += 1 }
        while lower < upper, isSpace(upper - 1) { upper -= 1 }
        return lower..<upper
    }
}
