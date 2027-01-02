import XCTest

@testable import Loquara

final class CatalogueTests: XCTestCase {
    private let catalogue = testCatalogue

    func testOnePackServesSeveralLanguages() {
        XCTAssertEqual(catalogue.missingPacks(for: ["pl", "cs", "en"], installed: []), ["pl-cs-sk", "en"])
        XCTAssertEqual(catalogue.missingPacks(for: ["cs"], installed: ["pl-cs-sk"]), [])
        XCTAssertTrue(catalogue.isReady("cs", installed: ["pl-cs-sk"]))
        XCTAssertFalse(catalogue.isReady("en", installed: ["pl-cs-sk"]))
    }

    func testPackIsUnusedWhenItsLastLanguageGoes() {
        let installed: Set = ["pl-cs-sk", "en"]
        XCTAssertEqual(catalogue.unusedPacks(for: ["cs", "en"], installed: installed), [])
        XCTAssertEqual(catalogue.unusedPacks(for: ["en"], installed: installed), ["pl-cs-sk"])
    }

    func testFirstDownloadIncludesTheSharedFiles() {
        XCTAssertEqual(catalogue.downloadBytes(for: ["pl", "cs"], installed: []), 46)
        XCTAssertEqual(catalogue.downloadBytes(for: ["en"], installed: ["pl-cs-sk"]), 30)
        XCTAssertEqual(catalogue.downloadBytes(for: ["cs"], installed: ["pl-cs-sk"]), 0)
    }

    func testSuggestsTheLanguagesOfThePhone() {
        XCTAssertEqual(catalogue.suggested(for: ["pl-PL", "en-GB", "en-US"]), ["pl", "en"])
        XCTAssertEqual(catalogue.suggested(for: ["zh-CN"]), ["zh-Hans"])
        XCTAssertEqual(catalogue.suggested(for: ["zh-TW"]), ["zh-Hant"])
        XCTAssertEqual(catalogue.suggested(for: ["zh-Hant-CN"]), ["zh-Hant"])
        XCTAssertEqual(catalogue.suggested(for: ["xx"]), ["en"])
    }

    func testLanguagesHaveReadableNames() throws {
        let polish = try XCTUnwrap(catalogue.language("pl"))
        let german = try XCTUnwrap(catalogue.language("de"))
        XCTAssertEqual(polish.displayName(in: Locale(identifier: "en")), "Polish")
        XCTAssertEqual(polish.nativeName, "Polski")
        XCTAssertEqual(german.sentenceName(in: Locale(identifier: "en")), "German")
        XCTAssertEqual(german.sentenceName(in: Locale(identifier: "pl")), "niemiecki")
        XCTAssertEqual(catalogue.language("zh-Hant")?.shortName, "ZH")
    }
}
