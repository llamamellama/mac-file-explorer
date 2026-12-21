import CryptoKit
import Foundation
import Security

/// Keeps the key that encrypts the saved index in the user's login Keychain.
/// Only this app can read the item without a prompt, so another app that
/// reads the index file can't decrypt it.
///
/// The Keychain calls here are the older login-keychain ones. A Developer ID
/// build could use the data-protection keychain with an access group, which
/// ties the item to the signing team; an ad hoc build can't.
public enum IndexKeychain {
    public static let service = "MacFileExplorer index key"
    /// Fixed, so no setting another program could change picks the item.
    public static let defaultAccount = "index-key"

    public enum Failure: Error {
        /// The item exists but this build may not read it, and it couldn't be replaced.
        case accessDenied(OSStatus)
        /// The login keychain is locked; nothing was read, deleted or replaced.
        case locked
        case unexpected(OSStatus)
    }

    /// Returns the key for `account`, creating it if it doesn't exist.
    /// Never shows a Keychain prompt. If the item exists but this build may
    /// not read it, or it doesn't look like one this app made (another app
    /// could read it too), this fails with `.accessDenied`, unless
    /// `replaceIfDenied` is set: then it deletes the item, if macOS allows,
    /// and makes a new key. The old index then can't be read and is rebuilt.
    public static func key(account: String = defaultAccount, replaceIfDenied: Bool = false) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
        ]
        var result: CFTypeRef?
        let status = withoutPrompts { SecItemCopyMatching(query as CFDictionary, &result) }
        switch status {
        case errSecSuccess:
            let dict = result as? [String: Any]
            guard let data = dict?[kSecValueData as String] as? Data, data.count == 32 else {
                throw Failure.unexpected(status)
            }
            if let ref = dict?[kSecValueRef as String], CFGetTypeID(ref as CFTypeRef) == SecKeychainItemGetTypeID(),
               trustsOnlyThisApp(ref as! SecKeychainItem) {
                return SymmetricKey(data: data)
            }
            // Readable, but other apps may read it too: it may have been planted.
            if replaceIfDenied && delete(account: account) { return try create(account: account) }
            throw Failure.accessDenied(status)
        case errSecItemNotFound:
            return try create(account: account)
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            if isLocked() { throw Failure.locked }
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

    /// Deletes this service's items other than `keep`, such as keys left by
    /// earlier builds. Only the names are read, so nothing asks for a password.
    public static func removeOtherKeys(keeping keep: String = defaultAccount) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        guard withoutPrompts({ SecItemCopyMatching(query as CFDictionary, &result) }) == errSecSuccess,
              let items = result as? [[String: Any]] else { return }
        for item in items {
            if let account = item[kSecAttrAccount as String] as? String, account != keep { delete(account: account) }
        }
    }

    /// Whether the login keychain is locked.
    static func isLocked() -> Bool {
        var status: SecKeychainStatus = 0
        guard SecKeychainGetStatus(nil, &status) == errSecSuccess else { return false }
        return status & UInt32(kSecUnlockStateStatus) == 0
    }

    /// True if the item's access list lets only this app read it without
    /// asking. An item another program made could list any app, or itself.
    static func trustsOnlyThisApp(_ item: SecKeychainItem) -> Bool {
        var access: SecAccess?
        guard SecKeychainItemCopyAccess(item, &access) == errSecSuccess, let access,
              let acls = SecAccessCopyMatchingACLList(access, kSecACLAuthorizationDecrypt) as? [SecACL], !acls.isEmpty
        else { return false }
        var me: SecTrustedApplication?
        var myData: CFData?
        guard SecTrustedApplicationCreateFromPath(nil, &me) == errSecSuccess, let me,
              SecTrustedApplicationCopyData(me, &myData) == errSecSuccess, let mine = myData as Data? else { return false }
        for acl in acls {
            var apps: CFArray?
            var description: CFString?
            var prompt = SecKeychainPromptSelector()
            guard SecACLCopyContents(acl, &apps, &description, &prompt) == errSecSuccess,
                  let list = apps as? [SecTrustedApplication], !list.isEmpty  // no list: any app may read it
            else { return false }
            for app in list {
                var data: CFData?
                guard SecTrustedApplicationCopyData(app, &data) == errSecSuccess, (data as Data?) == mine else { return false }
            }
        }
        return true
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
        if status == errSecInteractionNotAllowed && isLocked() { throw Failure.locked }
        guard status == errSecSuccess else { throw Failure.unexpected(status) }
        return key
    }

    /// `kSecUseAuthenticationUIFail` doesn't cover the login keychain's
    /// per-app check, which would show a password prompt when another build
    /// of the app made the item. Turning off Keychain interaction for the call
    /// makes macOS refuse with errSecInteractionNotAllowed instead. The
    /// setting is process-wide, so calls are serialized.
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
