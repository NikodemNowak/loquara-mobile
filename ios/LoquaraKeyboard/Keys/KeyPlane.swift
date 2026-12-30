import CoreGraphics

/// Where every key of a page lies, and which one a finger means.
struct KeyPlane: Equatable {
    struct Placed: Equatable {
        let key: Key
        /// The visible key. Around it is a gap that also belongs to it.
        let frame: CGRect
    }

    private(set) var keys: [Placed] = []

    init() {}

    init(page: KeyPage, field: KeyField, hasGlobe: Bool, size: CGSize, gap: CGSize = CGSize(width: 5.6, height: 10)) {
        guard size.width > 0, size.height > 0 else { return }
        let rows = Self.rows(page: page, field: field, hasGlobe: hasGlobe)
        let unit = size.width / 10
        let height = size.height / CGFloat(rows.count)
        for (index, row) in rows.enumerated() {
            var x = (size.width - row.reduce(0) { $0 + $1.width } * unit) / 2
            for part in row {
                let width = part.width * unit
                if let key = part.key {
                    let cell = CGRect(x: x, y: CGFloat(index) * height, width: width, height: height)
                    keys.append(Placed(key: key, frame: cell.insetBy(dx: gap.width / 2, dy: gap.height / 2)))
                }
                x += width
            }
        }
    }

    /// The nearest key, so that no touch is lost between two of them.
    func key(at point: CGPoint) -> Placed? {
        keys.min { $0.frame.distance(to: point) < $1.frame.distance(to: point) }
    }

    private struct Part {
        /// Nil only takes room.
        let key: Key?
        /// In letters; ten of them fill a row.
        let width: CGFloat

        init(_ key: Key?, _ width: CGFloat) {
            self.key = key
            self.width = width
        }
    }

    private static func rows(page: KeyPage, field: KeyField, hasGlobe: Bool) -> [[Part]] {
        var rows = page.rows.map { $0.map { Part(.character($0), 1) } }
        let side = page.neighbour.map(Key.page) ?? .shift
        let wide = 7 / CGFloat(rows[2].count)
        let room = Part(nil, 0.2)
        rows[2] = page.rows[2].map { Part(.character($0), wide) }
        rows[2] = [Part(side, 1.3), room] + rows[2] + [room, Part(.backspace, 1.3)]
        var last = [Part(.page(page == .letters ? .numbers : .letters), 1.3)]
        if hasGlobe { last.append(Part(.globe, 1.1)) }
        // The other pages already have these characters.
        let extras = page != .letters ? [] : field.extras.map { Part(.character($0), 1) }
        let taken = last.reduce(0) { $0 + $1.width } + CGFloat(extras.count) + 2.3
        last += [Part(.space, 10 - taken)] + extras + [Part(.enter, 2.3)]
        return rows + [last]
    }
}

extension CGRect {
    fileprivate func distance(to point: CGPoint) -> CGFloat {
        let x = max(minX - point.x, 0, point.x - maxX)
        let y = max(minY - point.y, 0, point.y - maxY)
        return x * x + y * y
    }
}
