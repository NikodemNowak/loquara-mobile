import SwiftUI

/// The look of the app, the keyboard and the Live Activity. Screens use only these names.
///
/// Nothing here has a colour of its own: colour appears only in the light of a voice.
enum Theme {
    static let background = Color(uiColor: page)
    static let text = Color(uiColor: ink)
    static let secondaryText = text.opacity(0.65)
    static let line = text.opacity(0.2)
    static let fill = text.opacity(0.12)

    static let page = UIColor(light: 0xf7f8f8, dark: 0x0b0d0e)
    static let ink = UIColor(light: 0x101415, dark: 0xf3f5f5)

    static let titleFont = font("Medium", 31, .title)
    static let headlineFont = font("SemiBold", 18, .headline)
    static let bodyFont = font("Book", 18, .body)
    static let noteFont = font("Book", 19, .body)
    static let editorFont = font("Book", 22, .title3)
    static let labelFont = font("Medium", 16, .callout)
    static let captionFont = font("Book", 15, .subheadline)

    static let spacing: CGFloat = 16
    static let margin: CGFloat = 28
    static let minimumTarget: CGFloat = 44
    /// Lines of text do not get longer than this on an iPad.
    static let readableWidth: CGFloat = 640

    /// For the words that appear while somebody speaks.
    static func speechFont(_ size: DynamicTypeSize) -> UIFont {
        scaled("Medium", 32, .title1, size, maximum: 56)
    }

    /// Falls back to the system font where Onest is missing.
    static func scaled(
        _ weight: String,
        _ points: CGFloat,
        _ style: UIFont.TextStyle,
        _ size: DynamicTypeSize = .large,
        maximum: CGFloat = 200
    ) -> UIFont {
        let font = UIFont(name: "Onest-\(weight)", size: points) ?? .systemFont(ofSize: points, weight: .medium)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return UIFontMetrics(forTextStyle: style)
            .scaledFont(for: font, maximumPointSize: maximum, compatibleWith: traits)
    }

    private static func font(_ weight: String, _ size: CGFloat, _ style: Font.TextStyle) -> Font {
        .custom("Onest-\(weight)", size: size, relativeTo: style)
    }
}

extension UIColor {
    convenience init(light: UInt32, dark: UInt32) {
        self.init(dynamicProvider: { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
    }

    private convenience init(hex: UInt32) {
        let part = { (shift: UInt32) in CGFloat(hex >> shift & 0xff) / 255 }
        self.init(red: part(16), green: part(8), blue: part(0), alpha: 1)
    }
}
