import Foundation
import Security
import os

/// Small values that the app, its keyboard and its widget all see.
protocol SharedStore {
    var keys: [String] { get }
    func object(forKey key: String) -> Any?
    /// Nil removes the value.
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension SharedStore {
    func string(forKey key: String) -> String? { object(forKey: key) as? String }
    func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
}

extension UserDefaults: SharedStore {
    var keys: [String] { Array(dictionaryRepresentation().keys) }
}

/// For copies signed without the App Group, as sideloading tools do: the app and its extensions still have the
/// same keychain. The values never leave this phone.
struct KeychainStore: SharedStore {
    var service = "io.loquara.shared"

    var keys: [String] {
        var query = query()
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return [] }
        return (result as? [[CFString: Any]] ?? []).compactMap { $0[kSecAttrAccount] as? String }
    }

    func object(forKey key: String) -> Any? {
        var query = query(key)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data
        else { return nil }
        let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any]
        return list?.first
    }

    func set(_ value: Any?, forKey key: String) {
        guard let value else { return removeObject(forKey: key) }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: [value], format: .binary, options: 0)
        else { return }
        var status = SecItemUpdate(query(key) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(key)
            item[kSecValueData] = data
            // Dictation goes on while the phone is locked.
            item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status != errSecSuccess { Logger.loquara.error("The keychain refused \(key, privacy: .public): \(status)") }
    }

    func removeObject(forKey key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }

    /// iOS keeps the keychain of an app that was deleted.
    func removeAll() {
        SecItemDelete(query() as CFDictionary)
    }

    private func query(_ key: String? = nil) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        query[kSecAttrAccount] = key
        return query
    }
}
