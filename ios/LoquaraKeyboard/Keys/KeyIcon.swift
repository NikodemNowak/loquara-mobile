import UIKit

extension Icon {
    /// For a key: drawn once, then tinted by whoever shows it.
    @MainActor
    func image(size: CGFloat) -> UIImage {
        let key = "\(self) \(size)" as NSString
        if let found = Self.images.object(forKey: key) { return found }
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let image = UIGraphicsImageRenderer(bounds: bounds).image { renderer in
            let context = renderer.cgContext
            context.setLineWidth(Self.line(size))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(path(size: size).cgPath)
            context.drawPath(using: isFilled ? .fillStroke : .stroke)
        }
        .withRenderingMode(.alwaysTemplate)
        Self.images.setObject(image, forKey: key)
        return image
    }

    @MainActor private static let images = NSCache<NSString, UIImage>()
}
