import SwiftUI
import UIKit

/// All keys and all touches in one view, so that fast typing with several fingers loses nothing.
///
/// A key reacts when the finger lands. It types when the finger leaves, or already when the next one lands.
final class KeysView: UIView {
    private static let holdDelay: Duration = .milliseconds(330)
    /// Between two taps of the moving cursor.
    private static let stepPause: TimeInterval = 0.04

    /// A finger on the keyboard.
    private final class Press {
        let start: Key
        var placed: KeyPlane.Placed
        var balloon: KeyBalloon?
        /// Waits for a hold, or repeats.
        var task: Task<Void, Never>?
        /// Set while a held space bar moves the cursor.
        var slide: CursorSlide?
        /// The page to return to after sliding from its key to a sign.
        var origin: KeyPage?

        init(_ placed: KeyPlane.Placed) {
            start = placed.key
            self.placed = placed
        }
    }

    weak var controller: KeyboardViewController?
    private var steppedAt: TimeInterval = 0
    /// Called when somebody types, so that old messages can go.
    var onType: () -> Void = {}

    var languages: [String] = [] {
        didSet { if languages != oldValue { rebuild() } }
    }
    var hasGlobe = false {
        didSet { if hasGlobe != oldValue { rebuild() } }
    }

    private var typist = Typist()
    private var plane = KeyPlane()
    private var caps: [Key: KeyCap] = [:]
    private var presses: [UITouch: Press] = [:]
    /// In the order they landed.
    private var order: [UITouch] = []
    private var returnKey = UIReturnKeyType.default
    private var glyph: CGFloat = 22

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Not made from a file")
    }

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }
    private var before: String? { proxy?.documentContextBeforeInput }

    /// Reads the text field again.
    func refresh() {
        guard let proxy else { return }
        let page = typist.page
        returnKey = proxy.returnKeyType ?? .default
        let old = typist.field
        typist.update(field: KeyField(proxy), before: before)
        if page != typist.page || old != typist.field { rebuild() } else { relabel() }
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let metrics = KeyboardMetrics(traitCollection)
        glyph = metrics.glyph
        let next = plane(for: bounds.size)
        if next != plane { rebuild() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // iOS holds back touches near the edges to look for its own gestures. Keys there would feel late.
        for recognizer in window?.gestureRecognizers ?? [] { recognizer.delaysTouchesBegan = false }
        if window != nil { refresh() } else { release() }
    }

    private func plane(for size: CGSize) -> KeyPlane {
        let isLow = size.height < 170
        return KeyPlane(
            page: typist.page,
            field: typist.field,
            hasGlobe: hasGlobe,
            size: size,
            gap: CGSize(width: size.width > 600 ? 9 : 5.6, height: isLow ? 6 : 10)
        )
    }

    private func rebuild() {
        plane = plane(for: bounds.size)
        var unused = caps
        caps = [:]
        UIView.performWithoutAnimation {
            for placed in plane.keys {
                let cap = unused.removeValue(forKey: placed.key) ?? KeyCap(key: placed.key)
                cap.onActivate = { [weak self] in self?.activate(placed.key) }
                cap.frame = placed.frame
                if cap.superview == nil { insertSubview(cap, at: 0) }
                caps[placed.key] = cap
            }
            for cap in unused.values { cap.removeFromSuperview() }
            relabel()
        }
        accessibilityElements = plane.keys.compactMap { caps[$0.key] }
    }

    private func relabel() {
        for (key, cap) in caps {
            switch key {
            case .character(let character):
                cap.show(text: shown(character), size: glyph)
                cap.accessibilityLabel = shown(character)
                cap.accessibilityCustomActions = accents(of: character).map { accent in
                    UIAccessibilityCustomAction(name: shown(accent)) { [weak self] _ in
                        self?.type(accent)
                        return true
                    }
                }
            case .space:
                cap.show(text: localized("keyboard_space"), size: 15)
                cap.accessibilityLabel = localized("keyboard_space")
            case .enter:
                let title = returnKey.title
                if let title { cap.show(text: title, size: 15) } else { cap.show(.enter) }
                cap.accessibilityLabel = title ?? localized("keyboard_enter")
            case .backspace:
                cap.show(.backspace)
                cap.accessibilityLabel = localized("keyboard_backspace")
            case .shift:
                cap.show(typist.shift.icon)
                cap.accessibilityLabel = localized("keyboard_ios_shift")
                cap.accessibilityTraits = typist.shift == .off ? .keyboardKey : [.keyboardKey, .selected]
            case .globe:
                cap.show(.globe)
                cap.accessibilityLabel = localized("keyboard_ios_next")
            case .page(let page):
                cap.show(text: page.title, size: 15)
                cap.accessibilityLabel = page.name
            }
        }
    }

    private func shown(_ character: String) -> String {
        typist.shift == .off ? character : Typist.capital(of: character)
    }

    private func accents(of character: String) -> [String] {
        Accents.of(character, languages: languages)
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            // The next finger is down, so the one before has decided.
            for earlier in order where presses[earlier]?.placed.key.isTyped == true { finish(earlier) }
            guard let placed = plane.key(at: touch.location(in: self)) else { continue }
            let press = Press(placed)
            presses[touch] = press
            order.append(touch)
            begin(press, touch, event)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = presses[touch] else { continue }
            if press.start == .globe {
                switchKeyboard(event)
            } else {
                move(press, to: touch.location(in: self))
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if presses[touch]?.start == .globe { switchKeyboard(event) }
            finish(touch)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if presses[touch]?.start == .globe { switchKeyboard(event) }
            if let press = remove(touch) { lift(press) }
        }
    }

    private func begin(_ press: Press, _ touch: UITouch, _ event: UIEvent?) {
        UIDevice.current.playInputClick()
        controller?.haptics.play(.key)
        onType()
        switch press.start {
        case .character, .space, .enter:
            land(press)
        case .backspace:
            caps[.backspace]?.isPressed = true
            press.task = Task { await deleteWhileHeld() }
        case .shift:
            caps[.shift]?.isPressed = true
            perform(.shift)
        case .page:
            press.origin = typist.page
            perform(press.start)
        case .globe:
            caps[.globe]?.isPressed = true
            switchKeyboard(event)
        }
    }

    private func move(_ press: Press, to point: CGPoint) {
        if let balloon = press.balloon, balloon.options.count > 1 {
            if balloon.follow(point.x) { controller?.haptics.play(.step) }
        } else if press.slide != nil {
            slide(press, to: point.x)
        } else if press.start.isTyped || press.origin != nil {
            guard let next = plane.key(at: point), next != press.placed, next.key.isTyped else { return }
            lift(press)
            press.placed = next
            land(press)
        }
    }

    private func slide(_ press: Press, to x: CGFloat) {
        let now = CACurrentMediaTime()
        guard
            let move = press.slide?.follow(
                x,
                time: now,
                read: { (proxy?.documentContextBeforeInput, proxy?.documentContextAfterInput) }
            ), move.offset != 0
        else { return }
        proxy?.adjustTextPosition(byCharacterOffset: move.offset)
        if move.isKnown, now - steppedAt >= Self.stepPause {
            steppedAt = now
            controller?.haptics.play(.step)
        }
    }

    /// The finger is on this key now.
    private func land(_ press: Press) {
        let placed = press.placed
        caps[placed.key]?.isPressed = true
        if case .character(let character) = placed.key, traitCollection.userInterfaceIdiom == .phone {
            press.balloon = balloon([character], over: placed.frame)
        }
        press.task = Task { [weak self] in
            try? await Task.sleep(for: Self.holdDelay)
            if !Task.isCancelled { self?.hold(press) }
        }
    }

    private func hold(_ press: Press) {
        switch press.placed.key {
        case .character(let character):
            let options = accents(of: character)
            guard !options.isEmpty else { return }
            press.balloon?.removeFromSuperview()
            press.balloon = balloon(options, over: press.placed.frame)
            controller?.haptics.play(.step)
        case .space:
            guard let touch = presses.first(where: { $0.value === press })?.key else { return }
            press.slide = CursorSlide(
                x: touch.location(in: self).x,
                time: CACurrentMediaTime(),
                before: proxy?.documentContextBeforeInput,
                after: proxy?.documentContextAfterInput
            )
            for cap in caps.values { cap.alpha = 0.35 }
        default:
            break
        }
    }

    private func balloon(_ options: [String], over key: CGRect) -> KeyBalloon {
        let metrics = KeyboardMetrics(traitCollection)
        let balloon = KeyBalloon(
            options: options,
            shown: options.map(shown),
            over: key,
            within: CGRect(x: 0, y: -metrics.strip + 2, width: bounds.width, height: bounds.height + metrics.strip),
            height: metrics.row,
            glyph: options.count > 1 ? glyph + 1 : glyph + 9
        )
        addSubview(balloon)
        return balloon
    }

    /// The finger leaves the key it was on.
    private func lift(_ press: Press) {
        press.task?.cancel()
        press.task = nil
        press.balloon?.removeFromSuperview()
        press.balloon = nil
        caps[press.placed.key]?.isPressed = false
        caps[press.start]?.isPressed = false
        if press.slide != nil {
            for cap in caps.values { cap.alpha = 1 }
        }
    }

    private func finish(_ touch: UITouch) {
        guard let press = remove(touch) else { return }
        let accent = press.balloon.flatMap { $0.options.count > 1 ? $0.choice : nil }
        let movedCursor = press.slide != nil
        lift(press)
        guard press.placed.key.isTyped, !movedCursor else { return }
        if let accent { type(accent) } else { perform(press.placed.key) }
        if let origin = press.origin, typist.page != origin { perform(.page(origin)) }
    }

    private func remove(_ touch: UITouch) -> Press? {
        order.removeAll { $0 == touch }
        return presses.removeValue(forKey: touch)
    }

    private func release() {
        presses.values.forEach(lift)
        presses = [:]
        order = []
    }

    // MARK: - Text

    private func activate(_ key: Key) {
        onType()
        if key == .globe { controller?.advanceToNextInputMode() } else { perform(key) }
    }

    private func perform(_ key: Key) {
        change { $0.press(key, before: before, now: CACurrentMediaTime()) }
    }

    private func type(_ character: String) {
        change { $0.type(character, before: before) }
    }

    private func change(_ decide: (inout Typist) -> [Edit]) {
        let old = typist
        let edits = decide(&typist)
        for edit in edits {
            switch edit {
            case .insert(let text): controller?.insert(text)
            case .deleteBackward: controller?.deleteBackward()
            }
        }
        if old.page != typist.page { rebuild() } else if old.shift != typist.shift { relabel() }
    }

    private func deleteWhileHeld() async {
        perform(.backspace)
        try? await Task.sleep(for: .seconds(Backspace.delay))
        var count = 1
        while !Task.isCancelled {
            for _ in 0..<Backspace.length(after: count, before: before) { controller?.deleteBackward() }
            UIDevice.current.playInputClick()
            try? await Task.sleep(for: .seconds(Backspace.pause(after: count)))
            count += 1
        }
    }

    /// Goes to the next keyboard, or lists them all when held. iOS reads the touches itself.
    private func switchKeyboard(_ event: UIEvent?) {
        guard let event, let cap = caps[.globe] else { return }
        controller?.handleInputModeList(from: cap, with: event)
    }
}

/// Keys click like the system's, if the user has that turned on.
// swift-format-ignore: AvoidRetroactiveConformances
extension UIInputView: @retroactive UIInputViewAudioFeedback {
    public var enableInputClicksWhenVisible: Bool { true }
}

extension KeyField {
    @MainActor
    init(_ proxy: UITextDocumentProxy) {
        switch proxy.keyboardType ?? .default {
        case .numberPad, .phonePad, .decimalPad, .numbersAndPunctuation, .asciiCapableNumberPad: page = .numbers
        case .URL, .webSearch: purpose = .address
        case .emailAddress: purpose = .email
        default: break
        }
        switch proxy.autocapitalizationType ?? .sentences {
        case .none: capitals = .never
        case .words: capitals = .words
        case .allCharacters: capitals = .always
        default: capitals = .sentences
        }
        if purpose != .text { capitals = .never }
    }
}

extension Shift {
    fileprivate var icon: Icon {
        switch self {
        case .off: .shift
        case .once: .shiftOn
        case .locked: .capsLock
        }
    }
}

extension KeyPage {
    fileprivate var title: String {
        switch self {
        case .letters: "ABC"
        case .numbers: "123"
        case .symbols: "#+="
        }
    }

    fileprivate var name: String {
        switch self {
        case .letters: localized("keyboard_ios_letters")
        case .numbers: localized("keyboard_ios_numbers")
        case .symbols: localized("keyboard_ios_symbols")
        }
    }
}

extension UIReturnKeyType {
    /// Nil for a plain new line.
    fileprivate var title: String? {
        switch self {
        case .go: localized("keyboard_ios_go")
        case .search, .google, .yahoo: localized("keyboard_ios_search")
        case .send: localized("keyboard_ios_send")
        case .next, .continue: localized("common_continue")
        case .done: localized("record_finish")
        case .join: localized("keyboard_ios_join")
        case .route: localized("keyboard_ios_route")
        default: nil
        }
    }
}
