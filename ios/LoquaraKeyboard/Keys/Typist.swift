import Foundation

enum Shift {
    case off
    /// For one letter.
    case once
    case locked
}

/// What a key does to the text.
enum Edit: Equatable {
    case insert(String)
    case deleteBackward
}

/// Decides what the keys mean: pages, capitals and the full stop after two spaces.
struct Typist {
    private static let doubleTap: TimeInterval = 0.35
    private static let doubleSpace: TimeInterval = 0.8

    private(set) var page: KeyPage
    private(set) var shift = Shift.off
    private(set) var field: KeyField
    private var shiftedAt: TimeInterval?
    private var spacedAt: TimeInterval?
    /// Something was typed on this page, so a space leads back to the letters.
    private var hasTyped = false
    /// The text before the cursor that shift already answers to.
    private var known: String?

    init(field: KeyField = KeyField()) {
        self.field = field
        page = field.page
    }

    /// The text around the cursor changed, or another field took over.
    ///
    /// Fields report late, so what is known already must not undo a shift pressed since.
    mutating func update(field new: KeyField, before: String?) {
        if new != field {
            field = new
            show(new.page)
        } else if known == before ?? "" {
            return
        }
        known = before ?? ""
        guard shift != .locked else { return }
        shift = Self.needsCapital(after: before, field.capitals) ? .once : .off
    }

    /// `before` is the text in front of the cursor, `now` counts in seconds.
    mutating func press(_ key: Key, before: String?, now: TimeInterval) -> [Edit] {
        let lastSpace = spacedAt
        spacedAt = nil
        if key != .shift { shiftedAt = nil }
        switch key {
        case .character(let character): return type(character, before: before)
        case .space: return space(before: before, since: lastSpace.map { now - $0 }, now: now)
        case .enter: return finish([.insert("\n")], after: "\n")
        case .backspace:
            // The capital comes from what is left, once the field has reported it.
            return [.deleteBackward]
        case .shift: pressShift(now)
        case .page(let next): show(next)
        case .globe: break
        }
        return []
    }

    /// Types a letter or one of its accents as shift wants it.
    mutating func type(_ character: String, before: String?) -> [Edit] {
        let text = shift == .off ? character : Self.capital(of: character)
        hasTyped = true
        // After an apostrophe comes another letter.
        if character == "'", page != .letters, field.page == .letters { show(.letters) }
        return finish([.insert(text)], after: (before ?? "") + text)
    }

    static func capital(of character: String) -> String {
        let upper = character.uppercased()
        return upper.count == character.count ? upper : character
    }

    private mutating func space(before: String?, since last: TimeInterval?, now: TimeInterval) -> [Edit] {
        if page != .letters, hasTyped, field.page == .letters { show(.letters) }
        if let last, last < Self.doubleSpace, field.purpose == .text, Self.endsWithWordAndSpace(before) {
            return finish([.deleteBackward, .insert(". ")], after: ". ")
        }
        spacedAt = now
        return finish([.insert(" ")], after: (before ?? "") + " ")
    }

    private mutating func finish(_ edits: [Edit], after text: String) -> [Edit] {
        update(field: field, before: text)
        return edits
    }

    private mutating func pressShift(_ now: TimeInterval) {
        let isDouble = shiftedAt.map { now - $0 < Self.doubleTap } ?? false
        shiftedAt = isDouble ? nil : now
        if isDouble {
            shift = .locked
        } else {
            shift = shift == .off ? .once : .off
        }
    }

    private mutating func show(_ next: KeyPage) {
        page = next
        hasTyped = false
    }

    private static func endsWithWordAndSpace(_ text: String?) -> Bool {
        guard let text, text.last == " ", let previous = text.dropLast().last else { return false }
        return previous.isLetter || previous.isNumber || ")\"”’'%".contains(previous)
    }

    private static func needsCapital(after text: String?, _ capitals: KeyField.Capitals) -> Bool {
        let text = text ?? ""
        switch capitals {
        case .never: return false
        case .always: return true
        case .words: return text.last?.isWhitespace ?? true
        case .sentences:
            guard let last = text.last else { return true }
            if last.isNewline { return true }
            guard last.isWhitespace else { return false }
            let words = text.reversed().drop { $0.isWhitespace && !$0.isNewline }.drop { ")\"”’'»".contains($0) }
            return words.first.map { ".!?…".contains($0) || $0.isNewline } ?? true
        }
    }
}

/// How fast a held backspace deletes: letters first, then whole words.
enum Backspace {
    static let delay: TimeInterval = 0.42
    private static let lettersBeforeWords = 22

    static func pause(after count: Int) -> TimeInterval {
        if count >= lettersBeforeWords { return 0.2 }
        return max(0.045, 0.1 - Double(count) * 0.005)
    }

    /// How many characters to delete next.
    static func length(after count: Int, before: String?) -> Int {
        guard count >= lettersBeforeWords, let before, !before.isEmpty else { return 1 }
        let word = before.reversed().drop { $0.isWhitespace }.prefix { !$0.isWhitespace }
        let spaces = before.reversed().prefix { $0.isWhitespace }
        return max(1, spaces.count + word.count)
    }
}
