import Foundation
import Security

/// Minimal shared-Keychain access. The app writes the user's auth token after login;
/// the Share Extension reads it (App Group + Keychain Sharing) to call /save (spec §5, §14).
/// No keys other than the user's own session token are ever stored client-side.
enum Keychain {
    private static let tokenAccount = "supabase.access_token"

    static func saveToken(_ token: String) {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenAccount,
            kSecAttrAccessGroup as String: AppConfig.keychainAccessGroup,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess {
            // -34018 = missing entitlement (access group mismatch); surface instead of hiding.
            print("⚠️ Keychain.saveToken failed: OSStatus \(status)")
        }
    }

    static func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenAccount,
            kSecAttrAccessGroup as String: AppConfig.keychainAccessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenAccount,
            kSecAttrAccessGroup as String: AppConfig.keychainAccessGroup,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
