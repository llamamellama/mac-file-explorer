import AppKit
import CryptoKit
import ExplorerCore
import Observation
import SwiftUI

/// Settings keys shared by views (@AppStorage) and models.
enum Pref {
    static let startLocation = "startLocation"        // "thisMac", "home", "downloads", "desktop", "documents"
    static let defaultView = "defaultView"            // ViewMode raw value
    static let showHidden = "showHidden"
    static let showExtensions = "showExtensions"
    static let foldersFirst = "foldersFirst"
    static let pinned = "pinnedFolders"
    static let excludedPaths = "excludedPaths"
    static let includeExternal = "includeExternalVolumes"
    static let searchIncludeHidden = "searchIncludeHidden"
    static let searchIncludeSystem = "searchIncludeSystem"
    static let searchInsideWords = "searchMatchInsideWords"
    static let searchGroupByFolder = "searchGroupByFolder"
    static let globalShortcut = "globalSearchShortcut"
    static let recentSearches = "recentSearches"
    static let savedSearches = "savedSearches"
    static let hiddenColumns = "hiddenColumns"
    static let didOnboard = "didOnboard"
    static let hideAccessReminder = "hideAccessReminder"

    static func register() {
        UserDefaults.standard.register(defaults: [
            startLocation: "thisMac",
            defaultView: ViewMode.details.rawValue,
            showHidden: false,
            showExtensions: true,
            foldersFirst: true,
            includeExternal: false,
            searchIncludeHidden: true,
            searchIncludeSystem: true,
            searchInsideWords: false,
            globalShortcut: GlobalShortcut.Choice.controlOptionSpace.rawValue,
            hiddenColumns: ["created", "ext"],
        ])
    }
}

/// A search kept in the sidebar to run again with one click.
struct SavedSearch: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var query: String
}

/// App-wide state: the search index, pinned folders, the file clipboard.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let indexService: IndexService
    var indexStatus = IndexService.Status()
    /// Goes up when the index changes, so searches can refresh.
    var indexVersion = 0
    var hasFullDiskAccess = FileIndex.hasFullDiskAccess
    /// "Not Now" on the Full Disk Access reminder hides it until next launch.
    var accessReminderSnoozed = false
    var pinned: [URL] = []
    /// Items cut with Cmd+X, shown dimmed until pasted.
    var cutURLs: Set<URL> = []
    var cutChangeCount = -1
    var volumes: [URL] = []
    let operations = FileOperationCenter()
    /// The last searches, newest first. Kept on this Mac only.
    var recentSearches: [String] = []
    var savedSearches: [SavedSearch] = []
    /// A window opened by the global shortcut focuses its search box.
    @ObservationIgnored var pendingSearchFocus = false
    /// Every window's model, for the shortcut and mouse buttons. Not watched
    /// by views: windows register while SwiftUI builds them, and a watched
    /// change there would rebuild them again, forever.
    @ObservationIgnored private var explorers: [WeakExplorer] = []

    private init() {
        Pref.register()
        pinned = (UserDefaults.standard.stringArray(forKey: Pref.pinned) ?? []).map { URL(fileURLWithPath: $0) }
        recentSearches = UserDefaults.standard.stringArray(forKey: Pref.recentSearches) ?? []
        if let data = UserDefaults.standard.data(forKey: Pref.savedSearches),
           let list = try? JSONDecoder().decode([SavedSearch].self, from: data) {
            savedSearches = list
        }
        DispatchQueue.main.async { GlobalShortcut.apply() }
        indexService = IndexService(configuration: AppModel.makeIndexConfiguration(),
                                    cacheURL: IndexLocations.cacheURL,
                                    keyProvider: { AppModel.indexKey() })
        indexService.onStatus = { status in
            Task { @MainActor in AppModel.shared.indexStatus = status }
        }
        indexService.onChange = {
            Task { @MainActor in AppModel.shared.indexVersion += 1 }
        }
        refreshVolumes()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in AppModel.shared.volumesChanged() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in AppModel.shared.recheckFullDiskAccess() }
        }
        // The back and forward buttons on a mouse (buttons 4 and 5).
        NSEvent.addLocalMonitorForEvents(matching: .otherMouseUp) { event in
            guard event.buttonNumber == 3 || event.buttonNumber == 4 else { return event }
            // Local event monitors run on the main thread.
            nonisolated(unsafe) let e = event
            let handled = MainActor.assumeIsolated {
                guard let m = AppModel.shared.explorer(for: e.window) else { return false }
                if e.buttonNumber == 3 { m.goBack() } else { m.goForward() }
                return true
            }
            return handled ? nil : event
        }
    }

    func start() {
        indexService.start()
        if UserDefaults.standard.bool(forKey: Pref.didOnboard) { indexService.allowProtectedFolders() }
    }

    // MARK: - Index configuration

    static func makeIndexConfiguration() -> IndexConfiguration {
        var roots = ["/"]
        if UserDefaults.standard.bool(forKey: Pref.includeExternal) {
            roots += externalVolumePaths()
        }
        let excluded = UserDefaults.standard.stringArray(forKey: Pref.excludedPaths) ?? []
        return IndexConfiguration(roots: roots, excludedPaths: excluded, hasFullDiskAccess: FileIndex.hasFullDiskAccess)
    }

    static func externalVolumePaths() -> [String] {
        let keys: [URLResourceKey] = [.volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            guard v?.volumeIsRootFileSystem != true, v?.volumeIsLocal == true, v?.volumeIsBrowsable != false else { return nil }
            return url.path
        }
    }

    /// Rebuilds the index if the settings that shape it changed.
    func indexSettingsChanged() {
        let config = AppModel.makeIndexConfiguration()
        if config.signature != indexService.configuration.signature {
            indexService.rebuild(with: config)
        }
    }

    func rebuildIndex() {
        indexService.rebuild(with: AppModel.makeIndexConfiguration())
    }

    func recheckFullDiskAccess() {
        let now = FileIndex.hasFullDiskAccess
        if now != hasFullDiskAccess {
            hasFullDiskAccess = now
            indexSettingsChanged()
        }
    }

    /// The Keychain key that encrypts the saved index. If this build of the
    /// app may not read the existing key (a rebuild changed its signature),
    /// that key is replaced and the index is rebuilt once. With no key, the
    /// index stays in memory and nothing is written.
    nonisolated static func indexKey() -> SymmetricKey? {
        #if DEBUG
        // Test runs with their own folder use a throwaway key, not the Keychain.
        if ProcessInfo.processInfo.environment["MFE_SUPPORT_DIR"] != nil { return SymmetricKey(size: .bits256) }
        #endif
        do {
            let key = try IndexKeychain.key(replaceIfDenied: true)
            IndexKeychain.removeOtherKeys()  // keys left by earlier builds
            return key
        } catch IndexKeychain.Failure.locked {
            NSLog("MacFileExplorer: the login keychain is locked; the index won't be saved this time.")
            return nil
        } catch {
            NSLog("MacFileExplorer: no usable Keychain key; the index won't be saved to disk.")
            return nil
        }
    }

    // MARK: - Volumes

    func refreshVolumes() {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsBrowsableKey]
        volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.volumeIsBrowsableKey]))?.volumeIsBrowsable != false }
    }

    func volumesChanged() {
        refreshVolumes()
        if UserDefaults.standard.bool(forKey: Pref.includeExternal) { indexSettingsChanged() }
    }

    // MARK: - Pinned folders

    func isPinned(_ url: URL) -> Bool { pinned.contains(url.standardizedFileURL) }

    // MARK: - Searches

    static let recentLimit = 15

    func noteRecentSearch(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.count <= 300 else { return }
        recentSearches.removeAll { $0 == q }
        recentSearches.insert(q, at: 0)
        if recentSearches.count > AppModel.recentLimit { recentSearches.removeLast(recentSearches.count - AppModel.recentLimit) }
        UserDefaults.standard.set(recentSearches, forKey: Pref.recentSearches)
    }

    func clearRecentSearches() {
        recentSearches = []
        UserDefaults.standard.removeObject(forKey: Pref.recentSearches)
    }

    func saveSearch(name: String, query: String) {
        savedSearches.append(SavedSearch(name: name, query: query))
        storeSavedSearches()
    }

    func removeSavedSearch(_ s: SavedSearch) {
        savedSearches.removeAll { $0.id == s.id }
        storeSavedSearches()
    }

    func moveSavedSearches(from: IndexSet, to: Int) {
        savedSearches.move(fromOffsets: from, toOffset: to)
        storeSavedSearches()
    }

    private func storeSavedSearches() {
        if let data = try? JSONEncoder().encode(savedSearches) {
            UserDefaults.standard.set(data, forKey: Pref.savedSearches)
        }
    }

    // MARK: - Windows

    private struct WeakExplorer { weak var model: ExplorerModel? }

    func register(_ model: ExplorerModel) {
        explorers.removeAll { $0.model == nil }
        explorers.append(WeakExplorer(model: model))
    }

    func explorer(for window: NSWindow?) -> ExplorerModel? {
        guard let window else { return nil }
        return explorers.compactMap(\.model).first { $0.window === window }
    }

    /// For the global shortcut: the front window's search box, or a new window.
    func focusSearchInFrontWindow() {
        let models = explorers.compactMap(\.model)
        let front = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 } + NSApp.orderedWindows.filter(\.isVisible)
        for w in front {
            if let m = models.first(where: { $0.window === w }) {
                w.makeKeyAndOrderFront(nil)
                m.focusSearch()
                return
            }
        }
        pendingSearchFocus = true
        TabCoordinator.openWindow(path: nil)
    }

    func pin(_ url: URL) {
        let u = url.standardizedFileURL
        guard !pinned.contains(u) else { return }
        pinned.append(u)
        savePinned()
    }

    func unpin(_ url: URL) {
        pinned.removeAll { $0 == url.standardizedFileURL }
        savePinned()
    }

    func movePinned(from: IndexSet, to: Int) {
        pinned.move(fromOffsets: from, toOffset: to)
        savePinned()
    }

    private func savePinned() {
        UserDefaults.standard.set(pinned.map(\.path), forKey: Pref.pinned)
    }

    // MARK: - Clipboard

    func copyToPasteboard(_ urls: [URL], cut: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        if cut {
            cutURLs = Set(urls)
            cutChangeCount = pb.changeCount
        } else {
            cutURLs = []
            cutChangeCount = -1
        }
    }

    /// File URLs on the pasteboard and whether they were cut here.
    func pasteboardFiles() -> (urls: [URL], isCut: Bool) {
        let pb = NSPasteboard.general
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return (urls, pb.changeCount == cutChangeCount && !cutURLs.isEmpty)
    }

    var canPaste: Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    func clearCut() {
        cutURLs = []
        cutChangeCount = -1
    }

    // MARK: - Standard places

    static let home = FileManager.default.homeDirectoryForCurrentUser

    static var standardFolders: [URL] {
        let fm = FileManager.default
        let dirs: [FileManager.SearchPathDirectory] = [.desktopDirectory, .downloadsDirectory, .documentDirectory,
                                                       .picturesDirectory, .musicDirectory, .moviesDirectory]
        return dirs.compactMap { fm.urls(for: $0, in: .userDomainMask).first }
    }

    static var iCloudDrive: URL? {
        let url = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var trash: URL { home.appendingPathComponent(".Trash") }

    static func startLocation() -> Location {
        let fm = FileManager.default
        switch UserDefaults.standard.string(forKey: Pref.startLocation) ?? "thisMac" {
        case "home": return .folder(home)
        case "downloads": return .folder(fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
        case "desktop": return .folder(fm.urls(for: .desktopDirectory, in: .userDomainMask)[0])
        case "documents": return .folder(fm.urls(for: .documentDirectory, in: .userDomainMask)[0])
        default: return .thisMac
        }
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
