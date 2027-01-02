import XCTest

@testable import Loquara

@MainActor
final class LanguagePacksTests: XCTestCase {
    private let core = FakeSpeechCore()
    private lazy var settings = SettingsStore(file: Sandbox().settingsFile)
    private lazy var packs = LanguagePacks(core: core, settings: settings)

    func testAddingLanguagesDownloadsTheirPacksOnce() async {
        await packs.add(["pl", "cs", "en"]).value
        XCTAssertEqual(core.downloaded, ["pl-cs-sk", "en"])
        XCTAssertEqual(packs.installed, ["pl-cs-sk", "en"])
        XCTAssertEqual(packs.downloads, [:])
        let usable = await packs.usableLanguages()
        XCTAssertEqual(usable, ["pl", "cs", "en"])
    }

    func testDownloadsWaitInLine() async {
        core.duringDownload = { [packs, core] in
            guard core.downloaded.isEmpty else { return }
            DispatchQueue.main.sync {
                MainActor.assumeIsolated { XCTAssertEqual(packs.download(of: "en"), .waiting) }
            }
        }
        await packs.add(["pl", "en"]).value
        XCTAssertEqual(core.downloaded.count, 2)
    }

    func testFailedDownloadCanBeTriedAgain() async {
        core.downloadFailure = .network
        await packs.add(["pl"]).value
        XCTAssertEqual(packs.download(of: "pl"), .failed(.network))
        XCTAssertFalse(packs.isReady("pl"))

        core.downloadFailure = nil
        await packs.downloadMissing().value
        XCTAssertNil(packs.download(of: "pl"))
        XCTAssertTrue(packs.isReady("pl"))
    }

    func testOnlyALostConnectionGoesOnWhenTheInternetIsBack() async {
        core.downloadFailure = .storage
        await packs.add(["en"]).value
        core.downloadFailure = nil
        await packs.onConnected()?.value
        XCTAssertEqual(packs.firstDownload(of: ["pl", "en"]), .failed(.storage))

        core.downloadFailure = .network
        await packs.add(["pl"]).value
        core.downloadFailure = nil
        await packs.onConnected()?.value
        XCTAssertTrue(packs.isReady("pl"))
    }

    func testRemovingLanguageCancelsItsDownload() async {
        core.duringDownload = { [packs] in
            DispatchQueue.main.sync { MainActor.assumeIsolated { _ = packs.remove("pl") } }
        }
        await packs.add(["pl"]).value
        XCTAssertEqual(core.downloaded, [])
        XCTAssertEqual(packs.installed, [])
        XCTAssertEqual(packs.downloads, [:])
    }

    func testRemovingLanguageKeepsPackThatAnotherOneNeeds() async {
        await packs.add(["pl", "cs"]).value
        await packs.remove("pl").value
        XCTAssertEqual(core.installed, ["pl-cs-sk"])
        await packs.remove("cs").value
        XCTAssertEqual(core.installed, [])
    }

    func testLanguageAddedAgainRightAfterRemovalIsDownloadedAgain() async {
        await packs.add(["pl"]).value
        let removal = packs.remove("pl")
        let addition = packs.add(["pl"])
        await removal.value
        await addition.value
        XCTAssertEqual(core.installed, ["pl-cs-sk"])
        XCTAssertTrue(packs.isReady("pl"))
    }

    func testFilesOfARemovedLanguageStayWhileItCanComeBack() async {
        await packs.add(["pl", "en"]).value
        await packs.remove("en", keepingFiles: true).value
        XCTAssertEqual(settings.value.languages, ["pl"])
        XCTAssertEqual(core.installed, ["pl-cs-sk", "en"])
        await packs.removeKeptFiles()
        XCTAssertEqual(core.installed, ["pl-cs-sk"])
    }

    func testSearchIgnoresSpacesAccentsAndCase() {
        let found = core.catalogue.languages(matching: "  ENG ")
        XCTAssertTrue(found.contains { $0.code == "en" })
        XCTAssertEqual(core.catalogue.languages(matching: "qqqq"), [])
    }

    func testOnlyTheChosenLanguageIsUsed() async {
        await packs.add(["pl", "en"]).value
        settings.update { $0.with(\.language, "en") }
        let usable = await packs.usableLanguages()
        XCTAssertEqual(usable, ["en"])
    }
}
