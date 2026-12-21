import AppKit
import Carbon.HIToolbox

/// A keyboard shortcut that brings up search from any app. It uses the
/// system's hot key service, which needs no Accessibility permission and
/// doesn't see any other keystrokes.
@MainActor
enum GlobalShortcut {
    enum Choice: String, CaseIterable, Identifiable {
        case controlOptionSpace, optionSpace, controlOptionF, off
        var id: String { rawValue }

        var title: String {
            switch self {
            case .controlOptionSpace: return L("⌃⌥Space")
            case .optionSpace: return L("⌥Space")
            case .controlOptionF: return "⌃⌥F"
            case .off: return L("Off")
            }
        }

        /// Virtual key code and Carbon modifier flags.
        var keys: (key: Int, modifiers: Int)? {
            switch self {
            case .controlOptionSpace: return (kVK_Space, controlKey | optionKey)
            case .optionSpace: return (kVK_Space, optionKey)
            case .controlOptionF: return (kVK_ANSI_F, controlKey | optionKey)
            case .off: return nil
            }
        }
    }

    static var current: Choice {
        Choice(rawValue: UserDefaults.standard.string(forKey: Pref.globalShortcut) ?? "") ?? .controlOptionSpace
    }

    private static var hotKey: EventHotKeyRef?
    private static var handlerInstalled = false
    /// False when another app already uses the chosen shortcut.
    private(set) static var isRegistered = false

    /// Registers the chosen shortcut, replacing the previous one.
    static func apply() {
        if let h = hotKey {
            UnregisterEventHotKey(h)
            hotKey = nil
        }
        isRegistered = false
        guard let keys = current.keys else { return }
        if !handlerInstalled {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { GlobalShortcut.fire() } }
                return noErr
            }, 1, &spec, nil, nil)
            handlerInstalled = true
        }
        let id = EventHotKeyID(signature: OSType(0x4D46_4553), id: 1)  // "MFES"
        isRegistered = RegisterEventHotKey(UInt32(keys.key), UInt32(keys.modifiers), id,
                                           GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    /// Brings the app forward with the search box ready for typing.
    static func fire() {
        NSApp.activate()
        AppModel.shared.focusSearchInFrontWindow()
    }
}
