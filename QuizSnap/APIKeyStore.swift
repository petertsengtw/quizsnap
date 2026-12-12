import Foundation
import Security

/// 用 Keychain 保存 API Key。
/// UserDefaults 是明文且會進備份；這裡用 ThisDeviceOnly，不會被備份或同步到其他裝置。
enum APIKeyStore {
    private static let service = "QuizSnap"
    private static let account = "anthropicAPIKey"
    /// 舊版用 @AppStorage 存的 key 名稱
    private static let legacyDefaultsKey = "anthropicAPIKey"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func load() -> String {
        migrateFromUserDefaults()

        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        SecItemDelete(baseQuery as CFDictionary)
        guard !key.isEmpty else { return true }

        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(key.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    /// 舊版存在 UserDefaults：成功搬進 Keychain 後才刪除，避免 key 遺失
    private static func migrateFromUserDefaults() {
        let defaults = UserDefaults.standard
        guard let legacy = defaults.string(forKey: legacyDefaultsKey) else { return }
        if legacy.isEmpty || save(legacy) {
            defaults.removeObject(forKey: legacyDefaultsKey)
        }
    }
}
