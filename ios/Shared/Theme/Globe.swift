import SwiftUI

/// A globe drawn in light: the outline, one meridian and Loquara's wave as the equator. White on the left, its
/// colours part on the right. It stands for a language that was heard, and its outline shows the download.
struct Globe: View {
    let size: CGFloat
    /// Download fraction, or nil for a whole outline.
    var progress: Double?
    /// No colour, as without internet.
    var isDim = false
    /// Where the wave is. Moving it shows that the recording is read again.
    var phase: Double = 0
    /// Half the width of the meridian, as a part of the radius.
    var turn: Double = 0.55

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some View {
        let isSmall = size <= 30
        let drawing = GlobeDrawing(
            size: size,
            scale: scale,
            // In steps, so that little is drawn again while a download runs.
            progress: progress.map { (max(0, min(1, $0)) * 50).rounded() / 50 },
            isDim: isDim,
            phase: phase,
            turn: turn,
            isLight: scheme == .light,
            isSmall: isSmall
        )
        let side = size * (1 + 2 * GlobeDrawing.padding)
        Image(decorative: drawing.image(), scale: scale)
            .resizable()
            .frame(width: side, height: side)
            .shadow(color: .white.opacity(scheme == .dark && !isSmall ? 0.18 : 0), radius: size * 0.1)
            .padding(-size * GlobeDrawing.padding)
            .frame(width: size, height: size)
            .flipsForRightToLeftLayoutDirection(false)
    }
}

/// The wave moves while the recording is read again, unless the user wants no motion.
struct ReadingGlobe: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { time in
            let seconds = reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate
            // Repeats, so that the pictures are cached.
            Globe(size: size, phase: Double(Int(seconds * 20) % 24) / 24 * 2 * .pi)
        }
    }
}

/// One slow turn when a question first appears.
struct TurningGlobe: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var isDone = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: isDone || reduceMotion)) { time in
            let part = isDone || reduceMotion ? 1 : min(1, time.date.timeIntervalSince(start) / 1.6)
            let eased = part * part * (3 - 2 * part)
            Globe(size: size, turn: abs(cos(acos(0.55) + eased * 2 * .pi)))
        }
        .task {
            try? await Task.sleep(for: .seconds(1.7))
            isDone = true
        }
    }
}

/// Twenty-four thin strokes added together on black, which then becomes the transparency.
private struct GlobeDrawing: Hashable {
    /// Room for the colours outside the circle, as a part of the size.
    static let padding: CGFloat = 0.22
    // NSCache is safe from any thread.
    nonisolated(unsafe) private static let cache = NSCache<NSString, CGImage>()
    private static let copies = 24
    private static let steps = 72

    let size: CGFloat
    let scale: CGFloat
    let progress: Double?
    let isDim: Bool
    let phase: Double
    let turn: Double
    let isLight: Bool
    let isSmall: Bool

    func image() -> CGImage {
        let key = "\(size) \(scale) \(progress ?? -1) \(isDim) \(phase) \(turn) \(isLight)" as NSString
        if let found = Self.cache.object(forKey: key) { return found }
        let image = draw()
        Self.cache.setObject(image, forKey: key)
        return image
    }

    private func draw() -> CGImage {
        let side = max(1, Int((size * (1 + 2 * Self.padding) * scale).rounded()))
        let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setBlendMode(.plusLighter)
        // Upwards on the screen is a smaller y, as in the drawings this follows.
        context.translateBy(x: 0, y: CGFloat(side))
        context.scaleBy(x: 1, y: -1)
        let line = (isSmall ? size * 0.065 : size * 0.059) * scale
        context.setLineWidth(line)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        let centre = Double(side) / 2
        let radius = Double(size * scale) / 2 * 0.94
        let spread = isSmall ? 0.5 : 1
        let turns = 2 * Double.pi

        func stroke(_ amount: Double, _ point: (Double, Double) -> CGPoint) {
            for copy in 0..<Self.copies {
                let k = (Double(copy) + 0.5) / Double(Self.copies)
                let (red, green, blue) = isDim ? (1, 1, 1) : Self.tint(k)
                let part = 1.55 / Double(Self.copies) * amount
                context.setStrokeColor(
                    red: min(1, red * part),
                    green: min(1, green * part),
                    blue: min(1, blue * part),
                    alpha: 1
                )
                context.beginPath()
                for step in 0...Self.steps {
                    let next = point(Double(step) / Double(Self.steps), k - 0.5)
                    if step == 0 { context.move(to: next) } else { context.addLine(to: next) }
                }
                context.strokePath()
            }
        }

        func circle(_ angle: Double, _ r: Double) -> CGPoint {
            CGPoint(x: centre + sin(angle) * r, y: centre - cos(angle) * r)
        }

        func ring(_ end: Double) -> (Double, Double) -> CGPoint {
            { v, c in
                let u = v * end
                let angle = u * turns
                let shift: Double
                let open: Double
                if progress == nil {
                    shift = 0.1
                    open = Self.smooth(0.14, 0.34, u) * Self.smooth(0.64, 0.42, u) * spread
                } else {
                    shift = 0
                    open = Self.smooth(min(0.24, end * 0.8), 0.08, end - u) * Self.smooth(0, 0.05, end - u) * spread
                }
                return circle(angle + c * shift * open, radius * (1 + c * 0.2 * open))
            }
        }

        if let progress {
            stroke(0.27) { v, _ in circle(v * turns, radius) }
            if progress > 0 { stroke(1, ring(progress)) }
        } else {
            stroke(1, ring(1))
        }
        stroke(0.8) { u, _ in
            CGPoint(x: centre + sin(u * turns) * radius * turn, y: centre - cos(u * turns) * radius)
        }
        stroke(1) { u, c in
            let x = -1 + 2 * u
            let open = Self.smooth(-0.15, 0.95, x) * spread
            let envelope = pow(max(0, 1 - x * x), 0.62)
            let wave = sin(x * 3.5 * (1 + c * 0.3 * open) + phase + c * 1.7 * open)
            return CGPoint(x: centre + x * radius, y: centre - envelope * 0.2 * radius * 1.55 * wave)
        }

        uncover(context, side: side)
        return context.makeImage()!
    }

    /// The brightness becomes the opacity. On a light page white turns into dark ink.
    private func uncover(_ context: CGContext, side: Int) {
        guard let data = context.data?.bindMemory(to: UInt8.self, capacity: side * side * 4) else { return }
        for start in stride(from: 0, to: side * side * 4, by: 4) {
            let red = Double(data[start])
            let green = Double(data[start + 1])
            let blue = Double(data[start + 2])
            let most = max(red, green, blue)
            // Premultiplied: on black the colour already is what it should be, and the brightness its opacity.
            data[start + 3] = UInt8(most)
            guard isLight, most > 0 else { continue }
            let white = min(red, green, blue) / most
            let dark = Self.smooth(0.35, 0.95, white) * Self.smooth(20, 150, most)
            for (offset, ink) in [(0, 0.06), (1, 0.07), (2, 0.075)] {
                let value = Double(data[start + offset]) / most * 0.82
                data[start + offset] = UInt8((value + (ink - value) * dark) * most)
            }
        }
    }

    private static func smooth(_ from: Double, _ to: Double, _ value: Double) -> Double {
        let part = min(1, max(0, (value - from) / (to - from)))
        return part * part * (3 - 2 * part)
    }

    /// From warm through white to cool.
    private static func tint(_ k: Double) -> (Double, Double, Double) {
        let warm = [1.0, 0.36, 0.12]
        let middle = [1.0, 0.93, 0.88]
        let cool = [0.16, 0.46, 1.0]
        let from = k < 0.5 ? warm : middle
        let to = k < 0.5 ? middle : cool
        let part = k < 0.5 ? k * 2 : k * 2 - 1
        let mixed = zip(from, to).map { $0 + ($1 - $0) * part }
        return (mixed[0] / 0.79, mixed[1] / 0.67, mixed[2] / 0.72)
    }
}
