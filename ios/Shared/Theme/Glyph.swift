import SwiftUI

/// Loquara's own signs for actions: a 24 grid, one line with round ends, one colour. The icons of places, drawn in
/// light, are pictures in the app.
enum Icon {
    case back, forward, close, add, done, page, menu, search, copy, delete, export, microphone, circle
    case pause, more, alert
    case shift, shiftOn, capsLock, backspace, enter, globe

    /// Points the way one reads.
    var isDirectional: Bool { self == .back || self == .forward || self == .page }
    var isFilled: Bool { self == .shiftOn || self == .capsLock }

    /// The line in points for an icon of `size`, a little heavier when small.
    static func line(_ size: CGFloat) -> CGFloat { (size < 22 ? 1.9 : 1.7) * size / 24 }

    func path(size: CGFloat) -> Path {
        var path = Path()
        func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: CGPoint(x: x, y: y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }
        func lines(_ points: [(CGFloat, CGFloat)]) {
            move(points[0].0, points[0].1)
            for point in points.dropFirst() { line(point.0, point.1) }
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) {
            path.addRoundedRect(
                in: CGRect(x: x, y: y, width: width, height: height),
                cornerSize: CGSize(width: radius, height: radius)
            )
        }
        func round(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
        }
        /// A corner from where the line is, through `corner`, towards `end`.
        func turn(_ cornerX: CGFloat, _ cornerY: CGFloat, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            path.addArc(
                tangent1End: CGPoint(x: cornerX, y: cornerY),
                tangent2End: CGPoint(x: x, y: y),
                radius: radius
            )
        }
        switch self {
        case .back:
            lines([(20, 12), (4, 12)])
            lines([(11, 5), (4, 12), (11, 19)])
        case .forward:
            lines([(4, 12), (20, 12)])
            lines([(13, 5), (20, 12), (13, 19)])
        case .close:
            lines([(6, 6), (18, 18)])
            lines([(18, 6), (6, 18)])
        case .add:
            lines([(12, 5), (12, 19)])
            lines([(5, 12), (19, 12)])
        case .done:
            lines([(5, 12.5), (9.7, 17.2), (19.5, 7)])
        case .page:
            lines([(9.5, 6), (15.5, 12), (9.5, 18)])
        case .menu:
            lines([(8, 9.5), (12, 5.5), (16, 9.5)])
            lines([(8, 14.5), (12, 18.5), (16, 14.5)])
        case .search:
            round(10.5, 10.5, 6.5)
            lines([(15.4, 15.4), (20.5, 20.5)])
        case .copy:
            box(8.5, 8.5, 12, 12, 3)
            move(15.5, 5.3)
            turn(14.6, 3.5, 6.5, 3.5, 2.6)
            turn(3.5, 3.5, 3.5, 12.8, 3)
            turn(3.5, 14.6, 5.3, 15.5, 2.6)
        case .delete:
            lines([(4, 6.5), (20, 6.5)])
            move(9, 6.5)
            turn(9, 3.5, 15, 3.5, 1.3)
            turn(15, 3.5, 15, 6.5, 1.3)
            line(15, 6.5)
            move(6, 6.5)
            turn(7, 20.5, 17, 20.5, 3)
            turn(17, 20.5, 18, 6.5, 3)
            line(18, 6.5)
        case .export:
            lines([(12, 15.5), (12, 4)])
            lines([(7.8, 8), (12, 4), (16.2, 8)])
            move(4, 14.5)
            turn(4, 21, 20, 21, 3)
            turn(20, 21, 20, 14.5, 3)
            line(20, 14.5)
        case .microphone:
            box(8.5, 3, 7, 11.5, 3.5)
            move(5, 11.5)
            path.addArc(
                center: CGPoint(x: 12, y: 11.5),
                radius: 7,
                startAngle: .degrees(180),
                endAngle: .degrees(0),
                clockwise: true
            )
            lines([(12, 18.5), (12, 21)])
        case .circle:
            round(12, 12, 9)
        case .pause:
            lines([(9, 6), (9, 18)])
            lines([(15, 6), (15, 18)])
        case .more:
            for x in [5.0, 12, 19] { lines([(x, 12), (x + 0.01, 12)]) }
        case .alert:
            lines([(12, 5), (12, 13.5)])
            lines([(12, 18.5), (12.01, 18.5)])
        case .shift, .shiftOn:
            lines([(12, 3.5), (20.5, 12), (16, 12), (16, 19.5), (8, 19.5), (8, 12), (3.5, 12)])
            path.closeSubpath()
        case .capsLock:
            lines([(12, 2.5), (20.5, 11), (16, 11), (16, 15.5), (8, 15.5), (8, 11), (3.5, 11)])
            path.closeSubpath()
            box(8, 18.5, 8, 2.5, 0.5)
        case .backspace:
            move(8.5, 5)
            turn(22, 5, 22, 19, 3)
            turn(22, 19, 8.5, 19, 3)
            lines([(8.5, 19), (2, 12), (8.5, 5)])
            lines([(11, 9), (17, 15)])
            lines([(17, 9), (11, 15)])
        case .enter:
            move(19.5, 6)
            turn(19.5, 14, 4.5, 14, 3)
            line(4.5, 14)
            lines([(9, 9.5), (4.5, 14), (9, 18.5)])
        case .globe:
            round(12, 12, 9)
            path.addEllipse(in: CGRect(x: 7.8, y: 3, width: 8.4, height: 18))
            lines([(3, 12), (21, 12)])
        }
        return path.applying(CGAffineTransform(scaleX: size / 24, y: size / 24))
    }
}

/// An `Icon` in the colour of the text around it. Decorative: whoever holds it names it.
struct Glyph: View {
    let icon: Icon
    var size: CGFloat = 20

    init(_ icon: Icon, size: CGFloat = 20) {
        self.icon = icon
        self.size = size
    }

    var body: some View {
        let path = icon.path(size: size)
        let stroke = StrokeStyle(lineWidth: Icon.line(size), lineCap: .round, lineJoin: .round)
        ZStack {
            if icon.isFilled { path.fill() }
            path.stroke(style: stroke)
        }
        .frame(width: size, height: size)
        .flipsForRightToLeftLayoutDirection(icon.isDirectional)
        .accessibilityHidden(true)
    }
}
