import Foundation

/// The button on the side of newer iPhones.
enum ActionButton {
    static let isThere = exists(on: model)

    /// iPhone 15 Pro and everything after it. iOS has no call for this.
    static func exists(on model: String) -> Bool {
        guard model.hasPrefix("iPhone") else { return false }
        let family = model.dropFirst("iPhone".count).prefix { $0 != "," }
        return Int(family).map { $0 >= 16 } ?? false
    }

    private static var model: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
