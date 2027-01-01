import Foundation
import Security

struct PersonalAPIKey: Sendable {
    static let elevenLabs = Self(service: "local.mangastudio.elevenlabs")
    static let googleTranslation = Self(service: "local.mangastudio.google-translation")
    private let service: String

    private var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: "personal-key",
    ] }
    func read() throws -> String? {
        var options = query
        options[kSecReturnData as String] = true
        options[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let code = SecItemCopyMatching(options as CFDictionary, &value)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let data = value as? Data, let key = String(data: data, encoding: .utf8)
        else { throw StudioError("无法读取钥匙串，请重新输入密钥。") }
        return key
    }
    func save(_ key: String) throws {
        guard !key.isEmpty, !key.contains(where: \.isWhitespace) else { throw StudioError("请输入有效的个人密钥。") }
        let new: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(new) { _, b in b } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StudioError("无法保存到本机钥匙串。") }
    }
    func delete() throws {
        let code = SecItemDelete(query as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else { throw StudioError("无法删除钥匙串中的密钥。") }
    }
}
