import SwiftUI

/// Text that arrives phrase by phrase: sharp at once, with a short trail of split light below it.
///
/// Phrases that are there from the beginning, or that replace others, simply stand there.
struct SpectrumText: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var clock = FrameClock()
    @State private var known: [String] = []
    /// When a phrase came, by its index.
    @State private var births: [Int: TimeInterval] = [:]
    @State private var isShown = false

    let phrases: [String]
    let font: UIFont
    let width: CGFloat
    var maximumRows = Int.max
    /// Animates even what is there from the beginning.
    var arrivesAtOnce = false

    var body: some View {
        let text = TextPieces(phrases, font: font, width: width, maximumRows: maximumRows)
        ZStack(alignment: .topLeading) {
            ForEach(text.pieces) { piece in
                ArrivingText(piece: piece, birth: birth(of: piece), font: font, clock: clock)
            }
        }
        .frame(width: width, height: text.height, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextPieces.join(phrases))
        .onChange(of: phrases, initial: true) { welcome() }
        .task(id: births) {
            guard !births.isEmpty else { return }
            clock.run()
            try? await Task.sleep(for: .seconds(ArrivingText.longest))
            guard !Task.isCancelled else { return }
            clock.stop()
            births = [:]
        }
        .onDisappear { clock.stop() }
    }

    /// Nil once it has arrived. A phrase that is not known yet waits for the next update, unseen.
    private func birth(of piece: TextPiece) -> TimeInterval? {
        if piece.phrase >= known.count { return .infinity }
        return births[piece.phrase]
    }

    private func welcome() {
        let continues = phrases.count > known.count && Array(phrases.prefix(known.count)) == known
        let isNew = isShown || arrivesAtOnce
        let now = CACurrentMediaTime()
        births = births.filter { continues && now - $0.value < ArrivingText.longest }
        if continues, isNew {
            for index in known.count..<phrases.count { births[index] = now }
        }
        known = phrases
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
