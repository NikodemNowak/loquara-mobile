import SwiftUI

/// The logo in one colour: a crest whose end opens wide.
struct Mark: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2
        var upper: [CGPoint] = []
        var lower: [CGPoint] = []
        for step in 0...60 {
            let x = -1 + CGFloat(step) / 30
            let slope = (Self.height(x + 0.01) - Self.height(x - 0.01)) / 0.02
            let length = hypot(1, slope)
            let half = 0.105 + 0.2 * pow(max(0, (x - 0.1) / 0.9), 1.6)
            upper.append(CGPoint(x: x + slope / length * half, y: Self.height(x) - half / length))
            lower.append(CGPoint(x: x - slope / length * half, y: Self.height(x) + half / length))
        }
        var path = Path()
        path.addLines(upper + lower.reversed())
        path.closeSubpath()
        return path.applying(
            CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: radius, y: radius)
        )
    }

    private static func height(_ x: CGFloat) -> CGFloat {
        let distance = (x + 0.16) / 0.4
        return 0.42 - 0.94 * exp(-distance * distance)
    }
}
