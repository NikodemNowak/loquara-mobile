import SwiftUI

extension Theme {
    static let card = Color(uiColor: UIColor(light: 0xffffff, dark: 0x1c2124))
    /// The quieter of two buttons on a card.
    static let cardButton = Color(uiColor: UIColor(light: 0xe3e8e8, dark: 0x343a3d))
    static let grey = Color(uiColor: UIColor(light: 0x596062, dark: 0x969c9e))

    static let cardTitleFont = Font.custom("Onest-SemiBold", size: 18, relativeTo: .headline)
    static let cardDetailFont = Font.custom("Onest-Book", size: 14, relativeTo: .footnote)
}

/// A button on a card, on the Lock Screen or in the keyboard: a capsule, white for yes.
struct PillStyle: ButtonStyle {
    var isMain = false
    var height: CGFloat = 48
    var fill: Color = Theme.cardButton
    /// Takes all the width it is given.
    var isWide = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.labelFont)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .foregroundStyle(isMain ? Theme.background : Theme.text)
            .padding(.horizontal, 16)
            .frame(maxWidth: isWide ? .infinity : nil)
            .frame(minHeight: height)
            .background(isMain ? Theme.text : fill, in: .capsule)
            // Easy to hit even where it is drawn small.
            .frame(minHeight: Theme.minimumTarget)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Buttons beside each other, each as wide as its share, or below each other where a word would not fit.
struct ButtonShares: Layout {
    var shares: [CGFloat] = [1, 1.35]
    var spacing: CGFloat = 8
    /// One below the other even where they would fit, as with very large text.
    var isStacked = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(spacing, +)
        let heights = widths(width, subviews).map { widths in
            zip(subviews, widths).map { $0.sizeThatFits(.init(width: $1, height: nil)).height }.max() ?? 0
        }
        if let heights { return CGSize(width: width, height: heights) }
        let stacked = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
        return CGSize(width: width, height: stacked.reduce(-spacing) { $0 + $1 + spacing })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        if let widths = widths(bounds.width, subviews) {
            var x = bounds.minX
            for (view, width) in zip(subviews, widths) {
                view.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: width, height: bounds.height))
                x += width + spacing
            }
        } else {
            var y = bounds.minY
            for view in subviews {
                let proposal = ProposedViewSize(width: bounds.width, height: nil)
                view.place(at: CGPoint(x: bounds.minX, y: y), proposal: proposal)
                y += view.sizeThatFits(proposal).height + spacing
            }
        }
    }

    /// Nil when they do not fit in one row.
    private func widths(_ total: CGFloat, _ subviews: Subviews) -> [CGFloat]? {
        if isStacked { return nil }
        let parts = subviews.indices.map { shares.indices.contains($0) ? shares[$0] : 1 }
        let free = total - spacing * CGFloat(max(0, subviews.count - 1))
        let widths = parts.map { free * $0 / parts.reduce(0, +) }
        let fits = zip(subviews, widths).allSatisfy { $0.sizeThatFits(.unspecified).width <= $1 + 0.5 }
        return fits ? widths : nil
    }
}
