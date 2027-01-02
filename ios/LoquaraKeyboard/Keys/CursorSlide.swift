import CoreGraphics
import Foundation

/// The cursor following a finger that slides on the held space bar. A slow finger moves it a character at a time,
/// a fast one further.
struct CursorSlide {
    private static let pointsPerCharacter: CGFloat = 9
    /// Points a second up to which every character is reached alone.
    private static let slow: CGFloat = 220
    private static let gain: CGFloat = 4

    private var x: CGFloat
    private var time: TimeInterval
    /// Parts of a character that the finger has covered.
    private var travel: CGFloat = 0
    /// The text on both sides of the cursor, as far as the field tells it. Kept here, as the field reports late.
    private var before: Substring
    private var after: Substring

    init(x: CGFloat, time: TimeInterval, before: String?, after: String?) {
        self.x = x
        self.time = time
        self.before = Substring(before ?? "")
        self.after = Substring(after ?? "")
    }

    /// How far the cursor moves for a finger now at `x`, in the units of the field (UTF-16), and whether it is
    /// known to have moved. `read` asks the field again where the known text is used up.
    mutating func follow(
        _ newX: CGFloat,
        time now: TimeInterval,
        read: () -> (before: String?, after: String?)
    ) -> (offset: Int, isKnown: Bool) {
        let distance = newX - x
        let speed = abs(distance) / CGFloat(max(now - time, 1.0 / 120))
        x = newX
        time = now
        let faster = min(Self.gain, 1 + max(0, speed - Self.slow) / Self.slow)
        travel += distance * faster / Self.pointsPerCharacter
        var steps = Int(travel)
        guard steps != 0 else { return (0, false) }
        travel -= CGFloat(steps)
        if before.isEmpty && after.isEmpty || Self.isExhausted(steps, before, after) {
            let text = read()
            before = Substring(text.before ?? "")
            after = Substring(text.after ?? "")
        }
        // The finger goes where the text is seen, and right to left it is read the other way.
        if Self.isRightToLeft(before, after) { steps = -steps }
        var offset = 0
        var moved = false
        while steps > 0, let character = after.first {
            after.removeFirst()
            before.append(character)
            offset += character.utf16.count
            steps -= 1
            moved = true
        }
        while steps < 0, let character = before.last {
            before.removeLast()
            after.insert(character, at: after.startIndex)
            offset -= character.utf16.count
            steps += 1
            moved = true
        }
        // Beyond what the field tells there may be another paragraph: one step finds out, without a word.
        if !moved { offset = steps > 0 ? 1 : -1 }
        return (offset, moved)
    }

    private static func isExhausted(_ steps: Int, _ before: Substring, _ after: Substring) -> Bool {
        steps > 0 ? after.isEmpty : before.isEmpty
    }

    private static func isRightToLeft(_ before: Substring, _ after: Substring) -> Bool {
        // The letter next to the cursor decides.
        for scalar in before.unicodeScalars.reversed() where scalar.properties.isAlphabetic {
            return isRightToLeft(scalar)
        }
        for scalar in after.unicodeScalars where scalar.properties.isAlphabetic {
            return isRightToLeft(scalar)
        }
        return false
    }

    private static func isRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
        // Hebrew, Arabic and their neighbours, and the presentation forms.
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: true
        default: false
        }
    }
}
