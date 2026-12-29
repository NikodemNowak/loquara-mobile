import SwiftUI

/// Exact design tokens mirrored from desktop Loquara (`src/app/theme.css`).
/// Pure SwiftUI so it compiles cleanly in both the main app and WidgetKit extension.
public extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

public enum LoquaraColors {
    public static let bg = Color(hex: 0x141414)
    public static let chrome = Color(hex: 0x0F0F0F)
    public static let surface = Color(hex: 0x1D1D1D)
    public static let surfaceBorder = Color.white.opacity(0.09)
    public static let surfaceRaised = Color(hex: 0x242424)
    public static let surfaceActive = Color(hex: 0x323232)

    public static let text = Color(hex: 0xF4F4F4)
    public static let muted = Color(hex: 0xACACAC)
    public static let faint = Color(hex: 0x8F8F8F)

    public static let accent = Color(hex: 0xECECEC)
    public static let accentText = Color(hex: 0x141414)
    public static let markPrimary = Color(hex: 0xEEEEF0)
    public static let lavender = Color(hex: 0xC6C0DB)
    public static let cardHighlight = Color.white.opacity(0.06)

    public static let recording = Color(hex: 0xE6979B)
    public static let recordingSoft = Color(hex: 0x382529)
    public static let danger = Color(hex: 0xF29EA6)

    public static let success = Color(hex: 0xA8CCB0)
    public static let successSoft = Color(hex: 0x243328)
    public static let warning = Color(hex: 0xE0C49A)

    public static let pillBg = Color(hex: 0x101010, alpha: 0.94)
    public static let pillBorder = Color.white.opacity(0.17)
}

public struct LoquaraCardModifier: ViewModifier {
    public var padding: CGFloat
    public var cornerRadius: CGFloat
    public var raised: Bool

    public init(padding: CGFloat = 16, cornerRadius: CGFloat = 16, raised: Bool = false) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.raised = raised
    }

    public func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(raised ? LoquaraColors.surfaceRaised : LoquaraColors.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [LoquaraColors.cardHighlight, .clear],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 1
                    )
                    .padding(0.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(LoquaraColors.surfaceBorder, lineWidth: 1)
            )
    }
}

public extension View {
    func loquaraCard(padding: CGFloat = 16, cornerRadius: CGFloat = 16, raised: Bool = false) -> some View {
        modifier(LoquaraCardModifier(padding: padding, cornerRadius: cornerRadius, raised: raised))
    }
}

/// Top-left interlocking ribbon fold from desktop Loquara (`app-icon.svg`, viewBox 32×32).
private struct LoquaraFoldTopLeft: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let s = side / 32.0
        let ox = (rect.width - side) / 2.0
        let oy = (rect.height - side) / 2.0
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }

        var path = Path()
        path.move(to: p(5, 17.5))
        path.addCurve(to: p(17, 5), control1: p(5, 9.8), control2: p(9.5, 5))
        path.addLine(to: p(27, 5))
        path.addLine(to: p(27, 11))
        path.addLine(to: p(17, 11))
        path.addCurve(to: p(11, 17.5), control1: p(13.4, 11), control2: p(11, 13.3))
        path.addLine(to: p(11, 21))
        path.addLine(to: p(5, 21))
        path.closeSubpath()
        return path
    }
}

/// Bottom-right interlocking ribbon fold from desktop Loquara (`app-icon.svg`, viewBox 32×32).
private struct LoquaraFoldBottomRight: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let s = side / 32.0
        let ox = (rect.width - side) / 2.0
        let oy = (rect.height - side) / 2.0
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }

        var path = Path()
        path.move(to: p(27, 14.5))
        path.addCurve(to: p(15, 27), control1: p(27, 22.2), control2: p(22.5, 27))
        path.addLine(to: p(5, 27))
        path.addLine(to: p(5, 21))
        path.addLine(to: p(15, 21))
        path.addCurve(to: p(21, 14.5), control1: p(18.6, 21), control2: p(21, 18.7))
        path.addLine(to: p(21, 11))
        path.addLine(to: p(27, 11))
        path.closeSubpath()
        return path
    }
}

/// Real Loquara two-fold ribbon brand mark matching desktop `app-icon.svg`.
public struct LoquaraMark: View {
    public var color: Color
    public var secondaryColor: Color
    public var size: CGFloat

    public init(
        color: Color = LoquaraColors.markPrimary,
        secondaryColor: Color = LoquaraColors.lavender,
        size: CGFloat = 20
    ) {
        self.color = color
        self.secondaryColor = secondaryColor
        self.size = size
    }

    public var body: some View {
        ZStack {
            LoquaraFoldTopLeft()
                .fill(color)
            LoquaraFoldBottomRight()
                .fill(secondaryColor)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Compact pill status indicator matching desktop Loquara's pill aesthetic.
public struct LoquaraStatusPill: View {
    public var text: String
    public var dotColor: Color
    public var pulsing: Bool

    public init(text: String, dotColor: Color = LoquaraColors.success, pulsing: Bool = false) {
        self.text = text
        self.dotColor = dotColor
        self.pulsing = pulsing
    }

    @State private var isDimmed = false

    public var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .opacity(pulsing && isDimmed ? 0.35 : 1.0)
                .animation(
                    pulsing
                        ? .easeInOut(duration: 0.75).repeatForever(autoreverses: true)
                        : .default,
                    value: isDimmed
                )
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(LoquaraColors.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(LoquaraColors.pillBg)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(LoquaraColors.pillBorder, lineWidth: 1)
        )
        .onAppear {
            if pulsing { isDimmed = true }
        }
        .onChange(of: pulsing) { _, newValue in
            isDimmed = newValue
        }
    }
}

/// Smooth animated vertical bars reacting to live microphone RMS level.
public struct LoquaraWaveform: View {
    public var level: Float
    public var isRecording: Bool
    public var isTranscribing: Bool
    public var barCount: Int

    public init(
        level: Float,
        isRecording: Bool,
        isTranscribing: Bool = false,
        barCount: Int = 21
    ) {
        self.level = level
        self.isRecording = isRecording
        self.isTranscribing = isTranscribing
        self.barCount = barCount
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 0.05, paused: !isRecording && !isTranscribing)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 4) {
                ForEach(0..<barCount, id: \.self) { index in
                    let height = barHeight(for: index, time: t)
                    Capsule(style: .continuous)
                        .fill(barColor(for: index))
                        .frame(width: 3.5, height: height)
                        .animation(.spring(response: 0.16, dampingFraction: 0.72), value: level)
                }
            }
            .frame(height: 44)
        }
    }

    private func barColor(for index: Int) -> Color {
        if isRecording {
            return LoquaraColors.recording
        } else if isTranscribing {
            return LoquaraColors.warning
        } else {
            return LoquaraColors.surfaceActive
        }
    }

    private func barHeight(for index: Int, time: TimeInterval) -> CGFloat {
        let center = Double(barCount - 1) / 2.0
        let dist = abs(Double(index) - center) / max(1.0, center)
        let envelope = max(0.18, 1.0 - dist * dist * 0.85)

        if isRecording {
            let phase = sin(time * 9.0 + Double(index) * 0.65) * 0.5 + 0.5
            let ripple = sin(time * 14.0 - Double(index) * 0.42) * 0.5 + 0.5
            let amp = max(0.10, min(1.0, Double(level) * 1.15))
            let combined = (0.28 + 0.72 * amp) * (0.45 + 0.35 * phase + 0.20 * ripple) * envelope
            return max(5, CGFloat(combined * 42.0))
        } else if isTranscribing {
            let wave = sin(time * 5.5 - Double(index) * 0.48) * 0.5 + 0.5
            let h = 6.0 + wave * 18.0 * envelope
            return CGFloat(h)
        } else {
            return max(4, CGFloat(6.0 * envelope))
        }
    }
}
