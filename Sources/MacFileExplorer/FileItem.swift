import AppKit
import ExplorerCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Where a window is: the This Mac page or a folder.
enum Location: Hashable {
    case thisMac
    case folder(URL)

    var url: URL? {
        if case let .folder(u) = self { return u }
        return nil
    }

    var title: String {
        switch self {
        case .thisMac: return L("This Mac")
        case let .folder(u): return FileItem.displayName(u)
        }
    }
}

/// One file or folder as the list shows it.
struct FileItem: Identifiable, Hashable {
    let url: URL
    let name: String
    /// macOS's name for a special folder in the app's language ("デスクトップ"
    /// for Desktop), as Finder shows it. Nil for everything else.
    var localizedFolderName: String?
    /// A folder you can open in the explorer (not an .app or other bundle).
    let isFolder: Bool
    let isPackage: Bool
    let isSymlink: Bool
    let isAlias: Bool
    let isHidden: Bool
    /// For folders and packages, the total of everything inside, filled in
    /// from the index after the listing loads; nil until then.
    var size: Int64?
    /// The folder's total skips parts macOS wouldn't let the app read.
    var sizeIsPartial = false
    let modified: Date?
    let created: Date?
    let kind: String
    /// For search results: the file is gone from disk.
    var isMissing = false
    /// Only in the cloud: opening, previewing or copying it downloads it.
    var isCloudOnly = false
    /// In iCloud Drive or a cloud service's folder (OneDrive, Dropbox …), so
    /// its download can be removed.
    var isInCloud = false
    /// An app, program or installer: opening it runs something.
    let runsCode: Bool
    /// Its Finder tags, read from the item itself.
    var tags: [FinderTag] = []

    var id: URL { url }
    var ext: String { url.pathExtension }
    var parent: URL { url.deletingLastPathComponent() }

    static func == (a: FileItem, b: FileItem) -> Bool { a.url == b.url }
    func hash(into h: inout Hasher) { h.combine(url) }

    /// The name as shown. Reordering characters and line breaks are made
    /// visible, and the extension of anything that runs code is always shown,
    /// so "invoice.pdf.app" can't pass for "invoice.pdf".
    /// The name to sort and group by: the one people see.
    var sortName: String { localizedFolderName ?? name }

    func displayName(showExtensions: Bool) -> String {
        if let localizedFolderName { return FileItem.visible(localizedFolderName) }
        if showExtensions || isFolder || ext.isEmpty || isPackage || runsCode { return FileItem.visible(name) }
        return FileItem.visible((name as NSString).deletingPathExtension)
    }

    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey, .creationDateKey, .localizedTypeDescriptionKey, .localizedNameKey,
        .isUbiquitousItemKey,
    ]

    /// A file the cloud service has stored only online ("dataless" on disk).
    /// The flag is set by iCloud and every File Provider service alike.
    /// A file whose contents are only in the cloud: the item itself, or for
    /// a symbolic link, the file it points to (opening the link downloads
    /// that). A folder in that state only lacks its listing, which comes in
    /// small, so folders don't count.
    static func isCloudOnly(_ path: String, _ st: stat) -> Bool {
        if isDataless(st) { return true }
        guard (st.st_mode & S_IFMT) == S_IFLNK else { return false }
        var target = stat()
        return stat(path, &target) == 0 && (target.st_mode & S_IFMT) != S_IFDIR && isDataless(target)
    }

    static func isDataless(_ st: stat) -> Bool { st.st_flags & 0x4000_0000 != 0 }  // SF_DATALESS

    /// The folders cloud services keep their files in.
    static let cloudRoots = [NSHomeDirectory() + "/Library/CloudStorage/", NSHomeDirectory() + "/Library/Mobile Documents/"]

    static func inCloudFolder(_ path: String) -> Bool { cloudRoots.contains { path.hasPrefix($0) } }

    /// Builds an item from resource values (folder listings, Spotlight results).
    init(url: URL) {
        let v = try? url.resourceValues(forKeys: Set(FileItem.resourceKeys))
        self.url = url
        name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        isSymlink = v?.isSymbolicLink ?? false
        isAlias = (v?.isAliasFile ?? false) && !isSymlink
        var dir = v?.isDirectory ?? false
        if isSymlink {
            dir = (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        }
        isPackage = v?.isPackage ?? false
        isFolder = dir && !isPackage
        if isFolder && !isSymlink, let shown = v?.localizedName, shown != name { localizedFolderName = shown }
        isHidden = v?.isHidden ?? url.lastPathComponent.hasPrefix(".")
        size = isFolder ? nil : Int64(v?.fileSize ?? 0)
        modified = v?.contentModificationDate
        created = v?.creationDate
        let baseKind = isFolder ? L("Folder") : (v?.localizedTypeDescription ?? TypeCache.describe(ext: url.pathExtension, isPackage: isPackage))
        kind = isSymlink ? L("%@ (symbolic link)", baseKind) : baseKind
        isMissing = v == nil
        runsCode = !isFolder && FileItem.runsCode(url)
        var st = stat()
        if lstat(url.path, &st) == 0 {
            isCloudOnly = !isFolder && FileItem.isCloudOnly(url.path, st)
            tags = FinderTags.read(path: url.path)
        }
        isInCloud = (v?.isUbiquitousItem ?? false) || FileItem.inCloudFolder(url.path)
    }

    /// Builds an item from the search index, refreshing it from disk with lstat.
    init(entry: EntryInfo) {
        url = URL(fileURLWithPath: entry.path, isDirectory: entry.isDirectory)
        name = entry.name
        isPackage = entry.isPackage
        isSymlink = entry.kind == .symlink
        isAlias = false
        isHidden = entry.flags.contains(.hidden)
        var st = stat()
        let exists = lstat(entry.path, &st) == 0
        isMissing = !exists || entry.isDeleted
        let dir = exists ? (st.st_mode & S_IFMT) == S_IFDIR : entry.isDirectory
        isFolder = dir && !isPackage
        if exists {
            size = isFolder ? nil : Int64(st.st_size)
            modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            created = Date(timeIntervalSince1970: TimeInterval(st.st_birthtimespec.tv_sec))
        } else {
            size = isFolder ? nil : Int64(entry.size)
            modified = entry.modified
            created = nil
        }
        let baseKind = isFolder ? L("Folder") : TypeCache.describe(ext: (entry.name as NSString).pathExtension, isPackage: isPackage)
        kind = isSymlink ? L("Symbolic link") : baseKind
        runsCode = !isFolder && !isMissing && FileItem.runsCode(url)
        isCloudOnly = exists && !isFolder && FileItem.isCloudOnly(entry.path, st)
        isInCloud = FileItem.inCloudFolder(entry.path)
        if exists { tags = FinderTags.read(path: entry.path) }
    }

    static func displayName(_ url: URL) -> String {
        if url.path == "/" { return volumeName(url) ?? "Macintosh HD" }
        return visible(FileManager.default.displayName(atPath: url.path))
    }

    static func volumeName(_ url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
    }
}

// MARK: - View options

enum ViewMode: String, CaseIterable, Identifiable {
    case extraLarge, large, medium, small, list, details, tiles, content, columns
    var id: String { rawValue }

    var title: String {
        switch self {
        case .extraLarge: return L("Extra Large Icons")
        case .large: return L("Large Icons")
        case .medium: return L("Medium Icons")
        case .small: return L("Small Icons")
        case .list: return L("List")
        case .details: return L("Details")
        case .tiles: return L("Tiles")
        case .content: return L("Content")
        case .columns: return L("Columns")
        }
    }

    var symbol: String {
        switch self {
        case .extraLarge: return "square.grid.2x2"
        case .large: return "square.grid.3x2"
        case .medium: return "square.grid.3x3"
        case .small: return "square.grid.4x3.fill"
        case .list: return "list.bullet.indent"
        case .details: return "list.bullet"
        case .tiles: return "rectangle.grid.2x2"
        case .content: return "list.bullet.rectangle"
        case .columns: return "rectangle.split.3x1"
        }
    }

    /// Cmd+1 … Cmd+8, in the same order as Windows' Ctrl+Shift+1 … 8, then
    /// Cmd+9 for Columns.
    var shortcut: Character {
        let n = (ViewMode.allCases.firstIndex(of: self) ?? 0) + 1
        // Only nine digits: a tenth view needs a shortcut of its own.
        assert(n <= 9, "No ⌘-digit left for \(self)")
        return n <= 9 ? Character(String(n)) : "0"
    }

    var iconSize: CGFloat {
        switch self {
        case .extraLarge: return 192
        case .large: return 96
        case .medium: return 56
        case .small, .list: return 16
        case .details, .columns: return 16
        case .tiles: return 48
        case .content: return 32
        }
    }

    var usesThumbnails: Bool { [.extraLarge, .large, .medium, .tiles, .content].contains(self) }

    /// Cmd+Plus / Cmd+Minus step through the icon views.
    var larger: ViewMode? {
        switch self {
        case .details, .list, .small, .columns: return .medium
        case .medium: return .large
        case .large: return .extraLarge
        default: return nil
        }
    }

    var smaller: ViewMode? {
        switch self {
        case .extraLarge: return .large
        case .large: return .medium
        case .medium: return .small
        case .small, .tiles, .content: return .details
        default: return nil
        }
    }
}

enum SortKey: String, CaseIterable, Identifiable {
    case relevance, name, folder, modified, kind, size, created, ext
    var id: String { rawValue }

    var title: String {
        switch self {
        case .relevance: return L("Relevance")
        case .name: return L("Name")
        case .folder: return L("Folder")
        case .modified: return L("Date Modified")
        case .kind: return L("Type")
        case .size: return L("Size")
        case .created: return L("Date Created")
        case .ext: return L("Extension")
        }
    }

    var resultSortKey: ResultSortKey {
        switch self {
        case .relevance: return .relevance
        case .name, .ext: return .name
        case .folder: return .folder
        case .modified: return .modified
        case .created: return .created
        case .kind: return .kind
        case .size: return .size
        }
    }
}

enum GroupBy: String, CaseIterable, Identifiable {
    case none, name, kind, modified, size
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return L("(None)")
        case .name: return L("Name")
        case .kind: return L("Type")
        case .modified: return L("Date Modified")
        case .size: return L("Size")
        }
    }
}

enum DetailPane: String {
    case none, details, preview
}

// MARK: - Folder loading

enum FolderLoader {
    enum LoadError: LocalizedError {
        case permission(URL), notFound(URL), other(String)

        var errorDescription: String? {
            switch self {
            case let .permission(u):
                return L("You don't have permission to open “%@”. macOS protects this folder. Allow Full Disk Access in System Settings to see it.", FileItem.displayName(u))
            case let .notFound(u): return L("“%@” no longer exists.", u.path)
            case let .other(s): return s
            }
        }
    }

    static func load(_ url: URL, showHidden: Bool) throws -> [FileItem] {
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: FileItem.resourceKeys,
                options: showHidden ? [] : [.skipsHiddenFiles])
            return urls.map { FileItem(url: $0) }
        } catch let error as CocoaError {
            switch error.code {
            case .fileReadNoPermission: throw LoadError.permission(url)
            case .fileReadNoSuchFile, .fileNoSuchFile: throw LoadError.notFound(url)
            default: throw LoadError.other(error.localizedDescription)
            }
        }
    }

    /// Sub-folders for menus and the sidebar tree.
    static func subfolders(of url: URL, showHidden: Bool = false) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: showHidden ? [] : [.skipsHiddenFiles])) ?? []
        return urls.filter {
            let v = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return v?.isDirectory == true && v?.isPackage != true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

// MARK: - Caches

/// Localized type names ("PDF document") by extension. Thread-safe.
enum TypeCache {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String] = [:]

    static func describe(ext: String, isPackage: Bool) -> String {
        let key = ext.lowercased()
        if key.isEmpty { return isPackage ? L("Package") : L("Document") }
        if key == "app" { return L("Application") }
        if let v = lock.withLock({ cache[key] }) { return v }
        let v = UTType(filenameExtension: key)?.localizedDescription ?? L("%@ File", key.uppercased())
        lock.withLock { cache[key] = v }
        return v
    }
}

@MainActor
enum IconCache {
    private static var byExtension: [String: NSImage] = [:]
    private static var byPath: [String: NSImage] = [:]
    static let folder: NSImage = NSWorkspace.shared.icon(for: .folder)
    static let document: NSImage = NSWorkspace.shared.icon(for: .data)

    static var specialPaths: Set<String> = {
        var s = Set(AppModel.standardFolders.map(\.path))
        s.insert(AppModel.home.path)
        s.insert("/")
        s.insert("/Applications")
        s.insert(AppModel.trash.path)
        if let i = AppModel.iCloudDrive { s.insert(i.path) }
        return s
    }()

    static func icon(for item: FileItem) -> NSImage {
        // A symlinked folder must not look like a plain folder: what you do
        // inside it happens to the folder it points to.
        if item.isSymlink && item.isFolder { return linkBadged(folder) }
        if item.isFolder {
            if specialPaths.contains(item.url.path) || item.url.path.hasPrefix("/Volumes/") && item.url.pathComponents.count == 3 {
                return pathIcon(item.url.path)
            }
            return folder
        }
        if item.isPackage || item.isAlias || item.isSymlink { return pathIcon(item.url.path) }
        let ext = item.ext.lowercased()
        if let i = byExtension[ext] { return i }
        let icon = UTType(filenameExtension: ext).map { NSWorkspace.shared.icon(for: $0) } ?? document
        byExtension[ext] = icon
        return icon
    }

    private static var badgedFolder: NSImage?

    /// The image with a link arrow in its lower left corner.
    static func linkBadged(_ base: NSImage) -> NSImage {
        if base === folder, let b = badgedFolder { return b }
        let size = NSSize(width: 256, height: 256)
        let image = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            if let arrow = NSImage(systemSymbolName: "arrow.up.right.square.fill", accessibilityDescription: L("Link")) {
                let config = NSImage.SymbolConfiguration(pointSize: 90, weight: .bold)
                    .applying(.init(paletteColors: [.white, .black]))
                let badge = arrow.withSymbolConfiguration(config) ?? arrow
                badge.draw(in: NSRect(x: 8, y: 8, width: 100, height: 100))
            }
            return true
        }
        if base === folder { badgedFolder = image }
        return image
    }

    static func pathIcon(_ path: String) -> NSImage {
        if let i = byPath[path] { return i }
        if byPath.count > 3000 { byPath.removeAll() }
        let i = NSWorkspace.shared.icon(forFile: path)
        byPath[path] = i
        return i
    }
}

/// Quick Look thumbnails for pictures, videos and documents.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: Set<String> = []

    init() { cache.countLimit = 800 }

    static let thumbnailExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "raw", "cr2", "nef", "arw",
        "dng", "psd", "pdf", "mov", "mp4", "m4v", "avi", "mkv", "key", "pages", "numbers", "svg", "avif",
    ]

    func thumbnail(for item: FileItem, size: CGFloat, completion: @escaping (NSImage) -> Void) -> NSImage? {
        // A file that's only in the cloud would be downloaded to draw it.
        guard !item.isFolder, !item.isMissing, !item.isCloudOnly,
              ThumbnailCache.thumbnailExtensions.contains(item.ext.lowercased()) else { return nil }
        let key = "\(item.url.path)#\(Int(size))#\(item.modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let img = cache.object(forKey: key) { return img }
        guard !inFlight.contains(key as String) else { return nil }
        inFlight.insert(key as String)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: size, height: size),
                                                   scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            let image = rep?.nsImage
            Task { @MainActor in
                ThumbnailCache.shared.inFlight.remove(key as String)
                if let image {
                    ThumbnailCache.shared.cache.setObject(image, forKey: key)
                    completion(image)
                }
            }
        }
        return nil
    }
}

// MARK: - Formatting

enum Format {
    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Loc.locale
        f.dateStyle = .short
        f.timeStyle = .short
        f.doesRelativeDateFormatting = false
        return f
    }()

    static func date(_ d: Date?) -> String { d.map { dateFormatter.string(from: $0) } ?? "" }

    static func size(_ n: Int64?) -> String {
        guard let n else { return "" }
        return ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    /// Windows shows sizes in KB in the details view.
    static func sizeKB(_ n: Int64?) -> String {
        guard let n else { return "" }
        if n < 1024 * 1024 * 10 {
            let kb = max(1, (n + 1023) / 1024)
            return L("%@ KB", number(n == 0 ? 0 : kb))
        }
        return ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static let numberFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Loc.locale
        f.numberStyle = .decimal
        return f
    }()

    static func number(_ n: Int64) -> String { numberFormatter.string(from: NSNumber(value: n)) ?? "\(n)" }

    static func count(_ n: Int) -> String { number(Int64(n)) }

    /// "0.25" or "0,25", by the app's language.
    static func seconds(_ t: TimeInterval, digits: Int) -> String {
        let f = NumberFormatter()
        f.locale = Loc.locale
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        f.minimumIntegerDigits = 1
        return f.string(from: NSNumber(value: t)) ?? String(format: "%.\(digits)f", t)
    }

    static func items(_ n: Int) -> String { Lp("%@ item", "%@ items", n, count(n)) }
}
