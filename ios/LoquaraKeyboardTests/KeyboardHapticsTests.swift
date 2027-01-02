import XCTest

@MainActor
private final class FakePlayer: HapticPlayer {
    private(set) var played: [Haptic] = []

    func prepare() {}
    func play(_ haptic: Haptic) { played.append(haptic) }
}

@MainActor
final class KeyboardHapticsTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let shared = SharedState(defaults: UserDefaults(suiteName: UUID().uuidString)!)
    private let player = FakePlayer()
    private var hasFullAccess = true
    private lazy var settings = SettingsStore(file: folder.appending(path: "settings.json"))

    private func makeModel() -> KeyboardModel {
        let dictation = KeyboardDictation(
            core: FakeCore(),
            microphone: FakeMicrophone(),
            settings: settings,
            shared: shared,
            inbox: NoteInbox(folder: folder.appending(path: "inbox")),
            recordings: RecordingFolder(url: folder.appending(path: "recordings")),
            recognition: RecognitionGuard(defaults: shared.defaults),
            copy: { _ in }
        )
        let model = KeyboardModel(settings: settings, dictation: dictation, shared: shared, signal: .group)
        model.haptics = .keyboard(player, model: model) { [unowned self] in hasFullAccess }
        return model
    }

    func testKeysAreSilentUntilTurnedOn() {
        let model = makeModel()
        model.haptics?.play(.key)
        XCTAssertEqual(player.played, [])
        settings.update { $0.with(\.keyHaptics, true).with(\.haptics, false) }
        model.haptics?.play(.key)
        model.haptics?.play(.step)
        XCTAssertEqual(player.played, [.key])
    }

    func testWithoutFullAccessNothingIsFelt() {
        hasFullAccess = false
        let model = makeModel()
        model.userStarts()
        model.userDiscards()
        XCTAssertEqual(player.played, [])
    }

    func testEndAndDiscardAreFeltOnce() {
        let model = makeModel()
        model.userStarts()
        model.userEnds()
        model.followHaptics()
        model.userDiscards()
        XCTAssertEqual(player.played.prefix(1), [.ended])
        XCTAssertEqual(player.played.filter { $0 == .discarded }.count, 1)
    }
}

