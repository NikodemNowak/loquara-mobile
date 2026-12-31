import SwiftUI

/// A piece of a long text that is laid out on its own, so that hours of it cost no more than a few minutes.
struct TextBlock: Identifiable, Equatable {
    /// Enough to fill a phone. A block ends with the phrase that gets there, and stays as it is.
    private static let length = 1_200
    private static let paragraph = "\n\n"

    let id: Int
    let phrases: [String]
    /// An empty line follows.
    var isApart = false

    /// The text of `phrases`, which grows at its end. There is always at least one block.
    static func blocks(of phrases: [String]) -> [TextBlock] {
        if phrases.count == 1, phrases[0].utf16.count > 2 * length { return blocks(ofNote: phrases[0]) }
        let groups = groups(of: phrases)
        if groups.isEmpty { return [TextBlock(id: 0, phrases: [])] }
        return groups.enumerated().map { TextBlock(id: $0.offset, phrases: Array($0.element)) }
    }

    /// A finished note has paragraphs.
    private static func blocks(ofNote text: String) -> [TextBlock] {
        let groups = groups(of: text.components(separatedBy: paragraph))
        return groups.enumerated().map { index, paragraphs in
            TextBlock(
                id: index,
                phrases: [paragraphs.joined(separator: paragraph)],
                isApart: index < groups.count - 1
            )
        }
    }

    private static func groups(of texts: [String]) -> [ArraySlice<String>] {
        var groups: [ArraySlice<String>] = []
        var (start, count) = (0, 0)
        for (index, text) in texts.enumerated() {
            count += text.utf16.count
            guard count >= length else { continue }
            groups.append(texts[start...index])
            (start, count) = (index + 1, 0)
        }
        if start < texts.count { groups.append(texts[start...]) }
        return groups
    }
}

/// `SpectrumText` for a text of any length. Only what is on the screen or close to it is drawn.
struct LongSpectrumText: View {
    let phrases: [String]
    let font: UIFont
    let width: CGFloat

    var body: some View {
        let blocks = TextBlock.blocks(of: phrases)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.dropLast()) { SettledBlock(block: $0, font: font, width: width) }
            if let last = blocks.last { SpectrumText(phrases: last.phrases, font: font, width: width).id(last.id) }
        }
    }
}

private struct SettledBlock: View {
    /// Points above and below the screen.
    private static let reach: CGFloat = 1_000

    let block: TextBlock
    let font: UIFont
    let width: CGFloat
    @State private var height: CGFloat?
    @State private var isNear = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if isNear { SpectrumText(phrases: block.phrases, font: font, width: width) }
        }
        .frame(width: width, height: height ?? measured, alignment: .topLeading)
        .padding(.bottom, block.isApart ? font.pointSize * 1.3 : 0)
        .onGeometryChange(for: Bool.self) { place in
            let frame = place.frame(in: .scrollView)
            let screen = place.bounds(of: .scrollView)?.height ?? 0
            return frame.maxY > -Self.reach && frame.minY < screen + Self.reach
        } action: {
            isNear = $0
        }
        .onChange(of: [width, font.pointSize], initial: true) { height = measured }
    }

    private var measured: CGFloat { TextPieces(block.phrases, font: font, width: width).height }
}
