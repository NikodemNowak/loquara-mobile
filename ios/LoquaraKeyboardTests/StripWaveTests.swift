import XCTest

@MainActor
final class StripWaveTests: XCTestCase {
    private let size = CGSize(width: 284, height: 58)

    /// The brightest red, green, blue and alpha in the picture, and how many rows are painted.
    private func look(open: Double, level: Float, isDark: Bool) throws -> (colour: [UInt8], rows: Int)? {
        let frame = WaveMotion.Frame(time: 1, open: open, levels: Array(repeating: level, count: 40))
        guard let image = WavePainter().picture(of: frame, swing: 25, size: size, isDark: isDark) else { return nil }
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        var colour: [UInt8] = [0, 0, 0, 0]
        var rows = 0
        for row in 0..<image.height {
            let bytes = data[row * image.bytesPerRow..<row * image.bytesPerRow + image.width * 4]
            for (index, byte) in bytes.enumerated() { colour[index % 4] = max(colour[index % 4], byte) }
            if bytes.contains(where: { $0 > 0 }) { rows += 1 }
        }
        return (colour, rows)
    }

    func testQuietLineIsWhiteOnDarkAndBlackOnLight() throws {
        let dark = try XCTUnwrap(look(open: 1, level: 0.05, isDark: true))
        XCTAssertGreaterThan(dark.colour.min()!, 250)
        let light = try XCTUnwrap(look(open: 1, level: 0.05, isDark: false))
        XCTAssertGreaterThan(light.colour[3], 250)
        XCTAssertLessThan(light.colour[0], 90)
    }

    func testVoiceSwingsAndRestDrawsNothing() throws {
        let quiet = try XCTUnwrap(look(open: 1, level: 0.05, isDark: true))
        let loud = try XCTUnwrap(look(open: 1, level: 1, isDark: true))
        XCTAssertGreaterThan(loud.rows, quiet.rows * 3)
        XCTAssertNil(try look(open: 0, level: 1, isDark: true))
    }

    /// Sixty times a second, next to recognition.
    func testPaintsQuickly() {
        let painter = WavePainter()
        let frame = WaveMotion.Frame(time: 1, open: 1, levels: Array(repeating: 1, count: 40))
        let start = ContinuousClock.now
        for _ in 0..<60 { _ = painter.picture(of: frame, swing: 25, size: size, isDark: true) }
        print("Painting the wave: \((ContinuousClock.now - start) / 60)")
    }
}
