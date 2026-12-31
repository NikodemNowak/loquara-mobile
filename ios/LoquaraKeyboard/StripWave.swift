import SwiftUI

/// The voice as a line of light, like `LiveWave` in the app.
///
/// Drawn without the GPU: once another app has come to the front, iOS may refuse it to a keyboard for good, and
/// then everything from a shader stays invisible.
struct StripWave: View {
    @Environment(\.accessibilityReduceMotion) private var isCalm
    /// A processor that also recognizes speech should not paint more often.
    @State private var clock = FrameClock(rate: 60)
    @State private var motion = WaveMotion()

    /// Loudness from 0 to 1, newest last.
    let levels: [Float]
    let isOn: Bool
    /// The microphone is taken, so the line waits.
    let isPaused: Bool

    var body: some View {
        WaveCanvas(
            moment: motion.frame(at: clock.now, level: levels.last ?? 0, isOn: isOn, isCalm: isCalm),
            swing: isCalm ? 15 : 25
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: [isOn, isPaused]) {
            if isOn && !isPaused { return await clock.run() }
            // Let it come to rest first.
            await clock.run(for: .seconds(1))
        }
    }
}

private struct WaveCanvas: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    let moment: WaveMotion.Frame
    let swing: CGFloat

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ view: UIView, context: Context) {
        // Without this every new picture would fade in.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer.contents = context.coordinator.picture(
            of: moment,
            swing: swing,
            size: view.bounds.size,
            isDark: colorScheme == .dark
        )
        CATransaction.commit()
    }

    func makeCoordinator() -> WavePainter { WavePainter() }
}

/// Paints one line per colour. Together they are white, and where the voice bends them apart they show.
@MainActor
final class WavePainter {
    private static let bands = 20
    /// Sharp enough for a line that is always in motion.
    private static let scale: CGFloat = 2
    /// Points between the corners of a line.
    private static let step: CGFloat = 2
    /// Points at both ends where the line fades.
    private static let fade: CGFloat = 34

    private var context: CGContext?

    /// Nil while there is nothing to see. `swing`: how far a loud voice goes, in points.
    func picture(of frame: WaveMotion.Frame, swing: CGFloat, size: CGSize, isDark: Bool) -> CGImage? {
        let (width, height) = (Int(size.width * Self.scale), Int(size.height * Self.scale))
        guard frame.open > 0.004, width > 0, height > 0, !frame.levels.isEmpty else { return nil }
        if context?.width != width || context?.height != height {
            context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
        guard let context else { return nil }
        context.saveGState()
        context.setBlendMode(.copy)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: Self.scale, y: Self.scale)
        context.setBlendMode(.plusLighter)
        context.setLineWidth(3.4 * (0.4 + 0.6 * frame.open))
        context.setLineJoin(.round)
        draw(frame, swing: swing, size: size, in: context)
        context.restoreGState()
        develop(context, visible: visibility(open: frame.open, width: width), isDark: isDark)
        return context.makeImage()
    }

    private func draw(_ frame: WaveMotion.Frame, swing: CGFloat, size: CGSize, in context: CGContext) {
        struct Corner {
            let x, swing, slow, fast, slowPerColour, fastPerColour: CGFloat
        }
        let unit = min(size.width * 0.405, 180)
        let corners = stride(from: 0, through: size.width + Self.step, by: Self.step).map { x in
            let d = (x - size.width * 0.46) / unit
            let split = Self.smooth((d + 0.55) / 1.05)
            return Corner(
                x: x,
                swing: swing * frame.open * 0.86 * exp(-pow(abs(d) / 0.95, 2.4))
                    * Self.loudness(frame.levels, at: 0.32 + d * 0.3),
                slow: d * 6.6 - frame.time * 5.2,
                fast: d * 11.3 - frame.time * 7.1 + 1.3,
                slowPerColour: d * 2.772 * split + 1.5 * split,
                fastPerColour: d * 3.39 * split + split
            )
        }
        for band in 0..<Self.bands {
            let part = (CGFloat(band) + 0.5) / CGFloat(Self.bands)
            let turn = part - 0.5
            let path = CGMutablePath()
            path.addLines(
                between: corners.map {
                    let wave = sin($0.slow + $0.slowPerColour * turn) + 0.34 * sin($0.fast + $0.fastPerColour * turn)
                    return CGPoint(x: $0.x, y: size.height / 2 - $0.swing * wave)
                }
            )
            let colour = Self.colour(part)
            context.setStrokeColor(red: colour.red, green: colour.green, blue: colour.blue, alpha: 1)
            context.addPath(path)
            context.strokePath()
        }
    }

    /// Light shines on a dark page. A light page loses the same light instead, so white turns black.
    private func develop(_ context: CGContext, visible: [Int], isDark: Bool) {
        guard let data = context.data else { return }
        let pixels = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * context.height)
        for row in 0..<context.height {
            var pixel = pixels + row * context.bytesPerRow
            for part in visible {
                let (red, green, blue) = (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
                let light = max(red, green, blue)
                pixel[0] = UInt8(((isDark ? red : light - red) * part) >> 8)
                pixel[1] = UInt8(((isDark ? green : light - green) * part) >> 8)
                pixel[2] = UInt8(((isDark ? blue : light - blue) * part) >> 8)
                pixel[3] = UInt8((light * part) >> 8)
                pixel += 4
            }
        }
    }

    /// For every column, from 0 to 256. The line opens from the middle.
    private func visibility(open: Double, width: Int) -> [Int] {
        let half = CGFloat(width) / Self.scale / 2
        let shown = open < 1 ? half * min(1, open * 1.6) : .infinity
        return (0..<width).map { column in
            let x = (CGFloat(column) + 0.5) / Self.scale
            let ends = Self.smooth(x / Self.fade) * Self.smooth((2 * half - x) / Self.fade)
            let opening = Self.smooth((shown - abs(x - half)) / 60)
            return Int(256 * ends * opening * min(1, open * 3))
        }
    }

    /// Colour at `part` from 0 (warm) to 1 (cool). All bands add up to twice white, which keeps the line solid
    /// where they begin to part.
    private static func colour(_ part: CGFloat) -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
        let (warm, middle, cool) = ([1, 0.36, 0.12], [1, 0.93, 0.88], [0.16, 0.46, 1.0])
        let (from, to, share) = part < 0.5 ? (warm, middle, part * 2) : (middle, cool, part * 2 - 1)
        let whole = [0.79, 0.67, 0.72]
        let parts = (0..<3).map { (from[$0] + (to[$0] - from[$0]) * share) / whole[$0] * 2 / CGFloat(bands) }
        return (parts[0], parts[1], parts[2])
    }

    /// Loudness `position` seconds ago; `levels` hold the last second, newest first.
    private static func loudness(_ levels: [Float], at position: CGFloat) -> CGFloat {
        let place = min(1, max(0, position)) * CGFloat(levels.count - 1)
        let index = Int(place)
        let (level, next) = (CGFloat(levels[index]), CGFloat(levels[min(index + 1, levels.count - 1)]))
        return level + (next - level) * (place - CGFloat(index))
    }

    private static func smooth(_ value: CGFloat) -> CGFloat {
        let part = min(1, max(0, value))
        return part * part * (3 - 2 * part)
    }
}
