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
    /// the app may not read it, this fails with `.accessDenied`. With
    /// `replaceIfDenied`, it instead deletes that item, if macOS allows,
    /// and makes a new key (the old index then can't be read and is rebuilt).
    public static func key(account: String, replaceIfDenied: Bool = false) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
        ]
        var item: CFTypeRef?
        let status = withoutPrompts { SecItemCopyMatching(query as CFDictionary, &item) }
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, data.count == 32 else { throw Failure.unexpected(status) }
            return SymmetricKey(data: data)
        case errSecItemNotFound:
            return try create(account: account)
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            if replaceIfDenied && delete(account: account) { return try create(account: account) }
            throw Failure.accessDenied(status)
        default:
            throw Failure.unexpected(status)
        }
    }

    /// Deletes the item for `account` without a prompt. Returns true if it's gone.
    @discardableResult
    public static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = withoutPrompts { SecItemDelete(query as CFDictionary) }
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func create(account: String) throws -> SymmetricKey {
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
        let status = withoutPrompts { SecItemAdd(add as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failure.unexpected(status) }
        return key
    }

    /// `kSecUseAuthenticationUIFail` doesn't cover the login keychain's
    /// per-app access check, which would show a password prompt when another
    /// build of the app made the item. Turning off Keychain interaction for
    /// the call makes macOS refuse with errSecInteractionNotAllowed instead.
    private static let promptLock = NSLock()
    private static func withoutPrompts(_ body: () -> OSStatus) -> OSStatus {
        promptLock.lock()
        defer { promptLock.unlock() }
        var allowed: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&allowed)
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
        return body()
    }
}
