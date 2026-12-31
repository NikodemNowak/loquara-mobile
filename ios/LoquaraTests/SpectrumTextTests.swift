import XCTest

@testable import Loquara

final class ArrivalsTests: XCTestCase {
    func testOnlyAddedWordsArrive() {
        var arrivals = Arrivals()
        arrivals.follow(2, birth: nil)
        XCTAssertFalse(arrivals.isMoving)
        arrivals.follow(3, birth: 1)
        arrivals.follow(3, birth: 2)
        arrivals.follow(5, birth: 3)
        XCTAssertEqual(arrivals.split(Arrivals.words(in: "a b c\n\nd e")), ["a b ", "c\n\n", "d e"])
        arrivals.settle(until: 1)
        XCTAssertEqual(arrivals.groups, [.init(words: 3), .init(words: 2, birth: 3)])
        arrivals.follow(2, birth: 4)
        XCTAssertEqual(arrivals.groups, [.init(words: 2)])
        arrivals.follow(0, birth: 5)
        XCTAssertEqual(arrivals.groups, [])
    }
}

final class TextBlockTests: XCTestCase {
    func testBlocksKeepEveryPhraseAndStayAsTheyAre() {
        let phrases = (0..<500).map { "Zdanie numer \($0)." }
        let blocks = TextBlock.blocks(of: phrases)
        XCTAssertEqual(blocks.flatMap(\.phrases), phrases)
        XCTAssertGreaterThan(blocks.count, 5)
        let earlier = TextBlock.blocks(of: Array(phrases[..<400]))
        XCTAssertEqual(Array(blocks.prefix(earlier.count - 1)), Array(earlier.dropLast()))
        XCTAssertEqual(TextBlock.blocks(of: []).count, 1)
    }

    func testLongNoteIsSplitAtItsParagraphs() {
        let paragraphs = (0..<20).map { "\($0) " + String(repeating: "słowo ", count: 100) + "\nkoniec" }
        let blocks = TextBlock.blocks(of: [paragraphs.joined(separator: "\n\n")])
        XCTAssertGreaterThan(blocks.count, 5)
        XCTAssertEqual(blocks.flatMap(\.phrases).joined(separator: "\n\n"), paragraphs.joined(separator: "\n\n"))
        XCTAssertEqual(blocks.last?.isApart, false)
        XCTAssertEqual(TextBlock.blocks(of: ["a\n\nb"]).map(\.phrases), [["a\n\nb"]])
    }
}

final class TextPiecesTests: XCTestCase {
    private let font = UIFont.systemFont(ofSize: 32)

    func testRowsStayWhenPhrasesFollow() {
        let phrases = ["Przełóż spotkanie na wtorek.", "Zapytaj Martę o próbki", "i weź ładowarkę do Łodzi."]
        let whole = TextPieces(phrases, font: font, width: 330).pieces
        let first = TextPieces([phrases[0]], font: font, width: 330).pieces
        let same = whole.filter { $0.phrase == 0 }
        XCTAssertEqual(first.map(\.text), same.map(\.text))
        XCTAssertEqual(first.map(\.frame.origin), same.map(\.frame.origin))
        XCTAssertEqual(whole.map(\.text).joined(separator: " "), phrases.joined(separator: " "))
        for piece in whole { XCTAssertLessThanOrEqual(piece.frame.maxX, 331) }
    }

    func testLineBreaksAndTextWithoutSpaces() {
        XCTAssertEqual(TextPieces(["a\nb"], font: font, width: 330).pieces.map(\.text), ["a", "b"])
        let long = TextPieces([String(repeating: "漢", count: 40)], font: font, width: 330)
        XCTAssertGreaterThan(long.pieces.count, 2)
        XCTAssertEqual(TextPieces.join(["a", "b\n", "c"]), "a b\nc")
    }
}
