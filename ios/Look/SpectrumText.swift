import SwiftUI

/// Text that arrives word by word: sharp at once, with a short trail of split light below it.
///
/// Words that are there from the beginning, or that replace others, simply stand there.
struct SpectrumText: View {
    @State private var clock = FrameClock()
    @State private var arrivals = Arrivals()
    @State private var isShown = false

    let phrases: [String]
    let font: UIFont
    let width: CGFloat
    var maximumRows = Int.max
    /// Animates even what is there from the beginning.
    var arrivesAtOnce = false

    var body: some View {
        let words = Arrivals.words(in: TextPieces.join(phrases))
        let arrivals = arrivals(of: words.count)
        let text = TextPieces(arrivals.split(words), font: font, width: width, maximumRows: maximumRows)
        ZStack(alignment: .topLeading) {
            ForEach(text.pieces) { piece in
                ArrivingText(piece: piece, birth: arrivals.groups[piece.phrase].birth, font: font, clock: clock)
            }
        }
        .frame(width: width, height: text.height, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextPieces.join(phrases))
        .onChange(of: phrases, initial: true) { welcome() }
        .task(id: arrivals) {
            guard self.arrivals.isMoving else { return clock.stop() }
            clock.run()
            try? await Task.sleep(for: .seconds(ArrivingText.longest))
            guard !Task.isCancelled else { return }
            self.arrivals.settle()
        }
        .onDisappear { clock.stop() }
    }

    /// Words that were not welcomed yet wait for the next update, unseen.
    private func arrivals(of words: Int) -> Arrivals {
        var arrivals = arrivals
        arrivals.follow(words, birth: .infinity)
        return arrivals
    }

    private func welcome() {
        let now = CACurrentMediaTime()
        var new = arrivals
        new.settle(until: now - ArrivingText.longest)
        new.follow(
            Arrivals.words(in: TextPieces.join(phrases)).count,
            birth: isShown || arrivesAtOnce ? now : nil
        )
        arrivals = new
        isShown = true
    }
}

private struct ArrivingText: View {
    /// Until every row of a phrase has settled.
    static let longest: TimeInterval = 2.8
    private static let sweep = 0.55
    private static let settling = 1.0
    private static let betweenRows = 0.16
    /// Later rows of a long text only fade in, all together.
    private static let litRows = 8

    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.displayScale) private var displayScale

    let piece: TextPiece
    let birth: TimeInterval?
    let font: UIFont
    let clock: FrameClock

    var body: some View {
        let em = font.pointSize
        let age = birth.map { clock.now - $0 - Self.betweenRows * Double(min(piece.row, Self.litRows)) } ?? .infinity
        let sweep = Self.sweep * min(1, piece.frame.width / (em * 10))
        let end = sweep + Self.settling
        let isPlain = isCalm || piece.row >= Self.litRows
        let insets = EdgeInsets(top: em * 0.3, leading: em * 0.7, bottom: em * 1.2, trailing: em * 0.7)
        Text(verbatim: piece.text)
            .font(Font(font as CTFont))
            .foregroundStyle(Theme.text)
            .lineLimit(1)
            .fixedSize()
            .padding(insets)
            .layerEffect(
                ShaderLibrary.spectrumText(
                    .float(min(max(age, 0), 10)),
                    .float(em),
                    .float(insets.leading),
                    .float(sweep / max(1, piece.frame.width)),
                    .float(end),
                    .float(displayScale),
                    .color(Theme.text),
                    .color(Theme.background)
                ),
                maxSampleOffset: CGSize(width: em * 0.6, height: em * 1.1),
                isEnabled: age < end && !isPlain
            )
            .opacity(isPlain ? min(1, max(0, age / 0.3)) : age > 0 ? 1 : 0)
            .offset(x: piece.frame.minX - insets.leading, y: piece.frame.minY - insets.top)
    }
}
