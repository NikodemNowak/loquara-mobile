import UIKit

/// How one key looks and what VoiceOver says about it. Touches go to `KeysView`.
final class KeyCap: UIView {
    let key: Key
    var onActivate: () -> Void = {}
    private let label = UILabel()
    private let icon = UIImageView()

    var isPressed = false {
        didSet { paint() }
    }

    init(key: Key) {
        self.key = key
        super.init(frame: .zero)
        layer.cornerRadius = 7
        layer.cornerCurve = .continuous
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        label.textAlignment = .center
        label.textColor = Theme.ink
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        icon.contentMode = .center
        icon.tintColor = Theme.ink
        addSubview(label)
        addSubview(icon)
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Not made from a file")
    }

    func show(text: String, size: CGFloat) {
        label.text = text
        label.font = UIFont(name: "Onest-Book", size: size) ?? .systemFont(ofSize: size)
        icon.image = nil
    }

    func show(symbol: String, size: CGFloat) {
        label.text = nil
        icon.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .regular)
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 2, dy: 0)
        icon.frame = bounds
    }

    override func accessibilityActivate() -> Bool {
        onActivate()
        return true
    }

    private func paint() {
        let isLight = key.isTyped && key != .enter
        backgroundColor = isPressed == isLight ? KeyColors.quiet : KeyColors.letter
    }
}

/// Keys lie on the keyboard's own background, so most of them let it through.
enum KeyColors {
    static let letter = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.2) : .white }
    static let quiet = UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.09) : UIColor(white: 0.1, alpha: 0.13)
    }
    static let balloon = UIColor(light: 0xffffff, dark: 0x54585a)
}

/// Rises above a pressed key: the letter itself, or the accents to choose from.
final class KeyBalloon: UIView {
    private static let padding: CGFloat = 5

    let options: [String]
    private(set) var selected: Int
    private let labels: [UILabel]
    private let highlight = UIView()
    private let optionWidth: CGFloat

    var choice: String { options[selected] }

    /// `area`: how far the balloon may reach, in the coordinates of the keys.
    init(options: [String], shown: [String], over key: CGRect, within area: CGRect, height: CGFloat, glyph: CGFloat) {
        let isChoice = options.count > 1
        let padding = isChoice ? Self.padding : 0
        let optionWidth = isChoice ? max(38, key.width) : key.width + 14
        self.optionWidth = optionWidth
        let width = optionWidth * CGFloat(options.count) + 2 * padding
        // The first option lies above the finger, on the side with more room.
        let opensLeft = isChoice && key.midX > area.midX
        self.options = opensLeft ? options.reversed() : options
        selected = opensLeft ? options.count - 1 : 0
        let reach = optionWidth / 2 + padding
        let start = opensLeft ? key.midX + reach - width : key.midX - reach
        let x = min(max(area.minX + 2, start), area.maxX - width - 2)
        labels = (opensLeft ? shown.reversed() : shown).map { text in
            let label = UILabel()
            label.text = text
            label.font = UIFont(name: "Onest-Book", size: glyph) ?? .systemFont(ofSize: glyph)
            label.textAlignment = .center
            return label
        }
        super.init(frame: CGRect(x: x, y: max(area.minY, key.minY - height - 6), width: width, height: height))
        backgroundColor = KeyColors.balloon
        layer.cornerRadius = 13
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 9
        layer.shadowOffset = CGSize(width: 0, height: 3)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 13).cgPath
        isUserInteractionEnabled = false
        highlight.backgroundColor = Theme.ink
        highlight.layer.cornerRadius = 9
        highlight.layer.cornerCurve = .continuous
        highlight.isHidden = !isChoice
        addSubview(highlight)
        for (index, label) in labels.enumerated() {
            label.frame = frame(of: index, isChoice: isChoice)
            addSubview(label)
        }
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Not made from a file")
    }

    /// Follows the finger, given in the coordinates of the keys. True if the choice changed.
    func follow(_ x: CGFloat) -> Bool {
        let index = Int(((x - frame.minX - Self.padding) / optionWidth).rounded(.down))
        let next = min(max(0, index), options.count - 1)
        guard next != selected else { return false }
        selected = next
        paint()
        return true
    }

    private func frame(of index: Int, isChoice: Bool) -> CGRect {
        guard isChoice else { return bounds }
        return CGRect(
            x: Self.padding + CGFloat(index) * optionWidth,
            y: Self.padding,
            width: optionWidth,
            height: bounds.height - 2 * Self.padding
        )
    }

    private func paint() {
        highlight.frame = labels[selected].frame
        for (index, label) in labels.enumerated() {
            label.textColor = index == selected && !highlight.isHidden ? Theme.page : Theme.ink
        }
    }
}
