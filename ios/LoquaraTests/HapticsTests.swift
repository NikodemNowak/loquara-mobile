import XCTest

@testable import Loquara

@MainActor
private final class FakePlayer: HapticPlayer {
    private(set) var played: [Haptic] = []

    func prepare() {}
    func play(_ haptic: Haptic) { played.append(haptic) }
}

@MainActor
final class HapticsTests: XCTestCase {
    private let player = FakePlayer()
    private var isRecording = false
    private var isOn = true
    private lazy var haptics = Haptics(
        player: player,
        isRecording: { [unowned self] in isRecording },
        allows: { [unowned self] _ in isOn }
    )

    func testNothingButTheEndsOfARecordingWhileItRuns() {
        isRecording = true
        for haptic: Haptic in [.listening, .step, .key, .achieved, .restored, .written, .ended] {
            haptics.play(haptic)
        }
        XCTAssertEqual(player.played, [.listening, .ended])
    }

    func testWrittenComesAfterAGapAndTheTextDoesNotWait() async {
        haptics.play(.ended)
        haptics.play(.written)
        XCTAssertEqual(player.played, [.ended])
        await haptics.pending?.value
        XCTAssertEqual(player.played, [.ended, .written])
    }

    func testWrittenLongAfterTheEndComesAtOnce() {
        haptics.play(.written)
        XCTAssertEqual(player.played, [.written])
    }

    func testOffIsSilent() {
        isOn = false
        haptics.play(.listening)
        haptics.play(.failed)
        XCTAssertEqual(player.played, [])
    }
}
