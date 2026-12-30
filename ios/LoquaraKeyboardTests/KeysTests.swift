import XCTest

final class TypistTests: XCTestCase {
    private var typist = Typist()
    private var text = ""
    private var now = 0.0

    /// Presses keys a second apart, like the real field does it.
    private func press(_ keys: Key..., pause: TimeInterval = 1) {
        for key in keys {
            now += pause
            for edit in typist.press(key, before: text, now: now) {
                switch edit {
                case .insert(let new): text += new
                case .deleteBackward: text.removeLast()
                }
            }
            typist.update(field: typist.field, before: text)
        }
    }

    private func start(_ field: KeyField = KeyField(), text: String = "") {
        typist = Typist(field: field)
        self.text = text
        typist.update(field: field, before: text)
    }

    func testSentencesBeginWithCapitals() {
        start()
        press(.character("a"), .character("b"), .character("."), .space, .character("ł"), .enter, .character("c"))
        XCTAssertEqual(text, "Ab. Ł\nC")
        start(text: "Ile? (Dwa.) ")
        XCTAssertEqual(typist.shift, .once)
        start(text: "3.5")
        XCTAssertEqual(typist.shift, .off)
    }

    func testCapitalsFollowTheField() {
        start(KeyField(capitals: .never))
        press(.character("a"))
        start(KeyField(capitals: .words), text: text + " ")
        press(.character("b"), .character("c"))
        start(KeyField(capitals: .always), text: text)
        press(.character("d"), .character("e"))
        XCTAssertEqual(text, "a BcDE")
    }

    func testShiftLastsForOneLetterAndADoubleTapLocksIt() {
        start(text: "x")
        press(.shift, .character("a"), .character("b"))
        press(.shift, pause: 1)
        press(.shift, pause: 0.2)
        press(.character("c"), .character("d"), .shift, .character("e"))
        XCTAssertEqual(text, "xAbCDe")
        press(.shift, .shift)
        XCTAssertEqual(typist.shift, .off, "two slow taps are not a double tap")
    }

    func testTwoSpacesMakeAFullStop() {
        start(text: "tak")
        press(.space)
        press(.space, pause: 0.2)
        XCTAssertEqual(text, "tak. ")
        XCTAssertEqual(typist.shift, .once)
        press(.space, pause: 0.2)
        XCTAssertEqual(text, "tak.  ")
        start(text: "nie")
        press(.space, .space)
        XCTAssertEqual(text, "nie  ", "slow spaces stay spaces")
    }

    func testSpaceLeadsBackToLetters() {
        start(text: "o")
        press(.page(.numbers), .space)
        XCTAssertEqual(typist.page, .numbers, "nothing was typed yet")
        press(.character("5"), .space)
        XCTAssertEqual(typist.page, .letters)
        press(.page(.numbers), .character("'"))
        XCTAssertEqual(typist.page, .letters)
    }

    func testNumberFieldsStartAndStayWithNumbers() {
        start(KeyField(page: .numbers))
        press(.character("1"), .space, .character("2"))
        XCTAssertEqual(typist.page, .numbers)
        XCTAssertEqual(text, "1 2")
    }

    func testCapitalsKeepOneLetter() {
        XCTAssertEqual(Typist.capital(of: "ż"), "Ż")
        XCTAssertEqual(Typist.capital(of: "ß"), "ß")
    }
}

final class KeyPlaneTests: XCTestCase {
    private let size = CGSize(width: 402, height: 216)

    private func plane(_ page: KeyPage = .letters, _ field: KeyField = KeyField(), globe: Bool = false) -> KeyPlane {
        KeyPlane(page: page, field: field, hasGlobe: globe, size: size)
    }

    func testEveryPageFillsTheWidthWithoutOverlaps() {
        for page in [KeyPage.letters, .numbers, .symbols] {
            for purpose in [KeyField.Purpose.text, .address, .email] {
                let keys = plane(page, KeyField(purpose: purpose), globe: true).keys
                XCTAssertEqual(Set(keys.map(\.key)).count, keys.count)
                for (index, one) in keys.enumerated() {
                    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(one.frame))
                    XCTAssertGreaterThan(one.frame.width, 25)
                    for other in keys.dropFirst(index + 1) { XCTAssertFalse(one.frame.intersects(other.frame)) }
                }
                XCTAssertGreaterThan(keys.last!.frame.maxX, size.width - 4)
            }
        }
    }

    func testGapsBelongToTheNearestKey() {
        let plane = plane()
        let q = plane.keys[0].frame
        XCTAssertEqual(plane.key(at: CGPoint(x: q.maxX + 1, y: q.midY))?.key, .character("q"))
        XCTAssertEqual(plane.key(at: CGPoint(x: q.maxX + 5, y: q.midY))?.key, .character("w"))
        XCTAssertEqual(plane.key(at: CGPoint(x: 0, y: 80))?.key, .character("a"))
        XCTAssertEqual(plane.key(at: CGPoint(x: 401, y: 80))?.key, .character("l"))
        XCTAssertEqual(plane.key(at: CGPoint(x: -5, y: 230))?.key, .page(.numbers))
        XCTAssertNil(KeyPlane().key(at: .zero))
    }

    func testGlobeAndExtraKeysAppearWhenNeeded() {
        XCTAssertFalse(plane().keys.contains { $0.key == .globe })
        XCTAssertTrue(plane(globe: true).keys.contains { $0.key == .globe })
        XCTAssertTrue(plane(.letters, KeyField(purpose: .email)).keys.contains { $0.key == .character("@") })
    }
}

final class AccentsTests: XCTestCase {
    func testPolishComesFirst() {
        XCTAssertEqual(Accents.of("z", languages: ["cs", "pl"]).prefix(3), ["ż", "ź", "ž"])
        XCTAssertEqual(Accents.of("o", languages: ["de", "pl"]).prefix(2), ["ó", "ö"])
    }

    func testLanguagesTheUserSpeaksComeBeforeTheRest() {
        XCTAssertEqual(Accents.of("e", languages: ["fr-FR"]).prefix(4), ["é", "è", "ê", "ë"])
        XCTAssertEqual(Accents.of("s", languages: ["de"]).first, "ß")
        XCTAssertTrue(Accents.of("e", languages: []).contains("ę"))
        XCTAssertEqual(Accents.of("q", languages: ["pl"]), [])
    }

    func testNothingRepeats() {
        for letter in "abcdefghijklmnopqrstuvwxyz.-'\"$".map(String.init) {
            let found = Accents.of(letter, languages: ["pl", "de", "fr", "cs", "hu"])
            XCTAssertEqual(Set(found).count, found.count)
        }
    }
}

final class BackspaceTests: XCTestCase {
    func testItAcceleratesFromLettersToWords() {
        XCTAssertGreaterThan(Backspace.pause(after: 1), Backspace.pause(after: 10))
        XCTAssertEqual(Backspace.length(after: 5, before: "jeden dwa"), 1)
        XCTAssertEqual(Backspace.length(after: 40, before: "jeden dwa"), 3)
        XCTAssertEqual(Backspace.length(after: 40, before: "jeden dwa  "), 5)
        XCTAssertEqual(Backspace.length(after: 40, before: nil), 1)
    }
}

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
