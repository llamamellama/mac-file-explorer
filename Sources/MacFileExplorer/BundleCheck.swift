import CoreFoundation
import Foundation
import Security

/// Refuses to run a copy of the app that was changed after it was built.
///
/// macOS checks the program itself, but not every file around it each time it
/// opens. The app can be allowed to see all files, and the text of its
/// buttons and warnings comes from files in the bundle; an edited one could
/// make "Delete" read "Cancel".
enum BundleCheck {
    static func requireIntact() {
        #if !DEBUG
        guard !isIntact() else { return }
        // Not in the app's language: the translations may be what changed.
        CFUserNotificationDisplayAlert(0, kCFUserNotificationStopAlertLevel, nil, nil, nil,
                                       "Mac File Explorer was changed after it was built" as CFString,  // not localized
                                       "It won't open, to keep your files safe. Delete this copy and install it again from the project's Releases page." as CFString,
                                       "Quit" as CFString, nil, nil, nil)
        exit(1)
        #endif
    }

    static func isIntact() -> Bool {
        var code: SecCode?
        var file: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file else { return false }
        return SecStaticCodeCheckValidity(file, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), nil) == errSecSuccess
    }
}
