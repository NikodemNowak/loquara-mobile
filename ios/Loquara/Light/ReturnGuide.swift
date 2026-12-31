import SwiftUI

/// One showing of the swipe that leads back to the app the user came from: a finger runs along the bottom
/// edge, the light follows it, and the screen gives way a little. Parts run from 0 to 1.
struct ReturnGesture {
    static let duration = 3.0
    /// A moment that says it all, for those who want no motion.
    static let still = 1.4

    let finger: Double
    let fingerOpacity: Double
    let press: Double
    /// How far the light has come, as a part of the width. It runs on when the finger is gone.
    let head: Double
    let rise: Double
    let light: Double
    let peek: Double

    init(at time: Double) {
        let part = { (from: Double, to: Double) in min(1, max(0, (time - from) / (to - from))) }
        let smooth = { (x: Double) in x * x * (3 - 2 * x) }
        finger = 0.17 + 0.67 * smooth(part(0.55, 1.55))
        fingerOpacity = part(0.1, 0.4) * (1 - part(1.6, 1.85))
        press = part(0.35, 0.55)
        head = finger + (1.75 - finger) * smooth(part(1.4, 2))
        rise = 1 - smooth(part(2.35, 2.9))
        light = part(0.4, 0.6) * (1 - part(2.5, 2.95))
        peek = sin(.pi * part(0.6, 2.1))
    }
}

/// Shows the way back after the keyboard has opened the app. The microphone already listens.
struct ReturnGuide: ViewModifier {
    private static let height: CGFloat = 220
    /// From the bottom of the screen, where iOS looks for the swipe.
    private static let edge: CGFloat = 24
    private static let fingerSize: CGFloat = 58
    private static let peek: CGFloat = 24

    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.displayScale) private var displayScale
    @State private var clock = FrameClock()
    @State private var motion = WaveMotion()
    @State private var since: TimeInterval?

    let isShown: Bool
    let levels: [Float]

    func body(content: Content) -> some View {
        let passed = since.map { max(0, clock.now - $0) } ?? 0
        let time = passed.truncatingRemainder(dividingBy: ReturnGesture.duration)
        let gesture = ReturnGesture(at: isCalm ? ReturnGesture.still : time)
        let peek: CGFloat = isShown && !isCalm ? gesture.peek * Self.peek : 0
        content
            .overlay(alignment: .bottom) {
                if isShown { light(gesture).transition(.opacity) }
            }
            .offset(x: peek)
            .overlay {
                Neighbour(width: peek)
                    .fill(Theme.text.opacity(0.35), style: FillStyle(eoFill: true))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .task(id: isShown) {
                guard isShown else { return }
                since = CACurrentMediaTime()
                await clock.run()
            }
    }

    private func light(_ gesture: ReturnGesture) -> some View {
        GeometryReader { area in
            let frame = motion.frame(at: clock.now, level: levels.last ?? 0, isOn: true, isCalm: isCalm)
            Rectangle()
                .colorEffect(
                    ShaderLibrary.edgeWave(
                        .boundingRect,
                        .float(frame.time),
                        .float(gesture.head * area.size.width),
                        .float2(gesture.rise, gesture.light),
                        .float(Self.edge),
                        .float(displayScale),
                        .color(Theme.background),
                        .floatArray(frame.levels)
                    )
                )
            finger
                .scaleEffect(1.15 - 0.15 * gesture.press)
                .opacity(gesture.fingerOpacity)
                .position(x: gesture.finger * area.size.width, y: area.size.height - Self.edge)
        }
        .frame(height: Self.height)
        // Fills the screen, so that it starts at its very bottom and not above the home indicator.
        .frame(maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var finger: some View {
        Circle()
            .fill(Theme.text)
            .frame(width: Self.fingerSize, height: Self.fingerSize)
            .overlay {
                Image(systemName: "arrow.right")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.background)
            }
            .background {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Theme.text.opacity(0.5), Theme.text.opacity(0)],
                            center: .center,
                            startRadius: 0,
                            endRadius: Self.fingerSize
                        )
                    )
                    .frame(width: 2 * Self.fingerSize, height: 2 * Self.fingerSize)
            }
    }
}

/// The edge of the app that comes back, left of a screen with round corners. Fill it with the even-odd rule.
private struct Neighbour: Shape {
    private static let corner: CGFloat = 50
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        guard width > 0.5 else { return Path() }
        var path = Path(CGRect(x: rect.minX, y: rect.minY, width: width + Self.corner, height: rect.height))
        // Only its left half lies within the strip.
        path.move(to: CGPoint(x: rect.minX + width + Self.corner, y: rect.minY))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX + width, y: rect.minY),
            tangent2End: CGPoint(x: rect.minX + width, y: rect.midY),
            radius: Self.corner
        )
        path.addArc(
            tangent1End: CGPoint(x: rect.minX + width, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX + width + Self.corner, y: rect.maxY),
            radius: Self.corner
        )
        path.addLine(to: CGPoint(x: rect.minX + width + Self.corner, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
