import Foundation

/// Which words of a growing text came when.
///
/// Recognition may still correct what it wrote. Only words that lengthen the text arrive; corrected ones
/// simply stand there.
struct Arrivals: Equatable {
    struct Group: Equatable {
        var words: Int
        /// Nil once they have settled.
        var birth: TimeInterval?
    }

    private(set) var groups: [Group] = []

    var isMoving: Bool { groups.contains { $0.birth != nil } }

    private var count: Int { groups.reduce(0) { $0 + $1.words } }

    /// The text has `words` words now. New ones come at `birth`, or were always there.
    mutating func follow(_ words: Int, birth: TimeInterval?) {
        var surplus = count - words
        if surplus < 0 { groups.append(Group(words: -surplus, birth: birth)) }
        while surplus > 0 {
            let removed = min(surplus, groups[groups.count - 1].words)
            groups[groups.count - 1].words -= removed
            if groups[groups.count - 1].words == 0 { groups.removeLast() }
            surplus -= removed
        }
    }

    /// Joins the groups that came until `time`, so that a long text stays one.
    mutating func settle(until time: TimeInterval = .infinity) {
        let isOld = { (group: Group) in group.birth.map { $0 <= time } ?? true }
        let old = groups.prefix(while: isOld).reduce(0) { $0 + $1.words }
        guard old > 0 else { return }
        groups = [Group(words: old)] + groups.drop(while: isOld)
    }

    /// The text of every group.
    func split(_ words: [Substring]) -> [String] {
        var rest = words[...]
        return groups.map { group in
            defer { rest = rest.dropFirst(group.words) }
            return rest.prefix(group.words).joined()
        }
    }

    /// Each with the space after it.
    static func words(in text: String) -> [Substring] {
        var words: [Substring] = []
        var start = text.startIndex
        var isAfterSpace = false
        for index in text.indices {
            let isSpace = text[index].isWhitespace
            if isAfterSpace, !isSpace {
                words.append(text[start..<index])
                start = index
            }
            isAfterSpace = isSpace
        }
        if start < text.endIndex { words.append(text[start...]) }
        return words
    }
}
