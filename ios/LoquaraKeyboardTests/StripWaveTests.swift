import XCTest

@MainActor
final class StripWaveTests: XCTestCase {
    private typealias Pixel = (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)
    private let size = CGSize(width: 284, height: 58)

    private func rows(open: Double = 1, level: Float, isDark: Bool = true) throws -> [[Pixel]]? {
        let frame = WaveMotion.Frame(time: 1, open: open, levels: Array(repeating: level, count: 40))
        guard let image = WavePainter().picture(of: frame, swing: 25, size: size, isDark: isDark) else { return nil }
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        return (0..<image.height).map { row in
            (0..<image.width).map { column in
                let at = row * image.bytesPerRow + column * 4
                return (data[at], data[at + 1], data[at + 2], data[at + 3])
            }
        }
    }

    func testLineIsWhiteOnDarkAndBlackOnLight() throws {
        let dark = try XCTUnwrap(rows(level: 0.05)).joined()
        XCTAssertTrue(dark.contains { min($0.red, $0.green, $0.blue, $0.alpha) > 250 })
        let light = try XCTUnwrap(rows(level: 0.05, isDark: false)).joined()
        XCTAssertTrue(light.contains { max($0.red, $0.green, $0.blue) < 5 && $0.alpha > 250 })
    }

    func testEndsFade() throws {
        let rows = try XCTUnwrap(rows(level: 0.05))
        let strengths = [4, 30, 80].map { column in rows.map { $0[column].alpha }.max()! }
        XCTAssertLessThan(strengths[0], 40)
        XCTAssertTrue((60..<220).contains(strengths[1]), "\(strengths)")
        XCTAssertGreaterThan(strengths[2], 250)
    }

    func testVoiceSwingsAndRestDrawsNothing() throws {
        let heights = try [Float(0.05), 1].map { level in
            try XCTUnwrap(rows(level: level)).filter { row in row.contains { $0.alpha > 0 } }.count
        }
        XCTAssertGreaterThan(heights[1], heights[0] * 3)
        XCTAssertNil(try rows(open: 0, level: 1))
    }
}
