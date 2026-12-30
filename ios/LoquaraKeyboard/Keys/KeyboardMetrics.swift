import UIKit

/// The size of the keyboard on different screens.
struct KeyboardMetrics: Equatable {
    let strip: CGFloat
    let row: CGFloat
    let bottom: CGFloat

    init(_ traits: UITraitCollection) {
        if traits.userInterfaceIdiom == .pad, traits.horizontalSizeClass == .regular {
            (strip, row, bottom) = (60, 62, 6)
        } else if traits.verticalSizeClass == .compact {
            (strip, row, bottom) = (42, 38, 2)
        } else {
            (strip, row, bottom) = (58, 54, 4)
        }
    }

    var keys: CGFloat { row * 4 }
    var height: CGFloat { strip + keys + bottom }
    var glyph: CGFloat { row > 60 ? 24 : row < 40 ? 19 : 22 }
}
