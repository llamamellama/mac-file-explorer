import CryptoKit
import Foundation
import Security

/// Keeps the key that encrypts the saved index in the user's login Keychain.
/// Only this app can read the item without a prompt, so another app that
/// reads the index file can't decrypt it.
public enum IndexKeychain {
    public static let service = "MacFileExplorer index key"

    public enum Failure: Error { case accessDenied(OSStatus), unexpected(OSStatus) }

    /// Returns the key for `account`, creating it if it doesn't exist.
    /// Never shows a Keychain prompt: if the item exists but this build of
    /// the app may not read it, this fails with `.accessDenied`.
    public static func key(account: String) throws -> SymmetricKey {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, data.count == 32 else { throw Failure.unexpected(status) }
            return SymmetricKey(data: data)
        case errSecItemNotFound:
            let key = SymmetricKey(size: .bits256)
            let data = key.withUnsafeBytes { Data($0) }
            let add: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrLabel as String: service,
                kSecAttrDescription as String: "Encrypts the Mac File Explorer search index",
                kSecValueData as String: data,
            ]
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw Failure.unexpected(addStatus) }
            return key
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            throw Failure.accessDenied(status)
        default:
            throw Failure.unexpected(status)
        }
    }
}
