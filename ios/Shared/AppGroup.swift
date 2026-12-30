import Foundation

/// The container the app shares with its keyboard and widget.
enum AppGroup {
    private static let declaredID = "group.io.loquara.mobile"

    /// Sideloading tools may register the group under a team-specific name, which makes the declared
    /// one inaccessible. The provisioning profile has the real one.
    static let id: String = {
        if isAccessible(declaredID) { return declaredID }
        return provisionedIDs()
            .filter { $0.lowercased().contains("loquara") }
            .sorted()
            .first(where: isAccessible) ?? declaredID
    }()

    /// False when the app was signed without the App Group.
    static var isAvailable: Bool { isAccessible(id) }

    static let container: URL =
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) ?? .applicationSupportDirectory

    /// The language packs, which the app downloads and the keyboard also reads.
    static let packs = container.appending(path: "packs", directoryHint: .isDirectory)

    private static func isAccessible(_ id: String) -> Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) != nil
    }

    private static func provisionedIDs() -> [String] {
        // The profile is a signed container with a plain XML plist inside.
        guard
            let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
            let data = try? Data(contentsOf: url),
            let start = data.range(of: Data("<?xml".utf8)),
            let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
            let plist = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound),
                format: nil
            ) as? [String: Any],
            let entitlements = plist["Entitlements"] as? [String: Any]
        else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }
}
