import Foundation
import CFileScan

/// What to scan.
public struct IndexConfiguration: Sendable, Equatable {
    public var roots: [String]
    public var excludedPaths: [String]
    public var hasFullDiskAccess: Bool
    /// The user's home folder. Not part of the signature.
    public var home: String = NSHomeDirectory()

    public init(roots: [String] = ["/"], excludedPaths: [String] = [],
                hasFullDiskAccess: Bool = FileIndex.hasFullDiskAccess) {
        self.roots = roots
        self.excludedPaths = excludedPaths
        self.hasFullDiskAccess = hasFullDiskAccess
    }

    /// Stored with the index. A different signature forces a rebuild.
    public var signature: String {
        "v6|" + roots.sorted().joined(separator: ",") + "|" + excludedPaths.sorted().joined(separator: ",")
            + "|fda=" + (hasFullDiskAccess ? "1" : "0")
    }

    /// Folders macOS asks the user about before an app may read them
    /// (Desktop, Documents, Downloads, cloud storage, external drives).
    /// Without Full Disk Access the first scan leaves these out, so a
    /// permission prompt nobody has answered can't stall it. They're
    /// scanned one at a time afterwards. Empty with Full Disk Access.
    public var promptProtectedFolders: [String] {
        guard !hasFullDiskAccess else { return [] }
        let h = FileIndex.normalize(path: home)
        let inHome = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage",
                      "Pictures/Photos Library.photoslibrary", "Library/Calendars", "Library/Reminders",
                      "Library/Application Support/AddressBook"].map { h + "/" + $0 }
        let drives = roots.map { FileIndex.normalize(path: $0) }.filter { $0.hasPrefix("/Volumes/") }
        return inHome + drives
    }
}

/// Rules shared by the full scan and incremental updates.
struct ScanRules: @unchecked Sendable {
    let excluded: Set<String>
    let hasFullDiskAccess: Bool
    /// Folders to leave for later (see `promptProtectedFolders`).
    let deferred: Set<String>

    init(_ config: IndexConfiguration, deferPrompts: Bool = false) {
        excluded = Set(config.excludedPaths.map { FileIndex.normalize(path: $0) })
        hasFullDiskAccess = config.hasFullDiskAccess
        deferred = deferPrompts ? Set(config.promptProtectedFolders) : []
    }

    static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "xpc", "appex", "photoslibrary",
        "musiclibrary", "tvlibrary", "photolibrary", "imovielibrary", "fcpbundle", "logicx",
        "band", "xcodeproj", "xcworkspace", "playground", "rtfd", "pages", "numbers", "key",
        "saver", "prefpane", "qlgenerator", "mdimporter", "wdgt", "component", "systemextension",
        "docset", "sparsebundle", "dsym", "lpdf", "scptd", "xcarchive", "pkg", "mpkg",
    ]

    static let lowPriorityTopLevel: Set<String> = [
        "System", "Library", "usr", "bin", "sbin", "private", "cores", "opt", "dev", "etc",
        "var", "tmp", "Volumes", "nix",
    ]

    static let lowPriorityNames: Set<String> = [
        "node_modules", "__pycache__", "DerivedData", "site-packages", "Caches", "bower_components",
    ]

    static func childPath(_ parent: String, _ name: String) -> String {
        parent == "/" ? "/" + name : parent + "/" + name
    }

    static func isHomeFolder(_ path: String) -> Bool {
        guard path.hasPrefix("/Users/") else { return false }
        return !path.dropFirst(7).contains("/")
    }

    /// ~/Library/Mobile Documents (iCloud Drive) and ~/Library/CloudStorage
    /// (OneDrive, Google Drive, Dropbox) sit inside ~/Library but hold the
    /// user's own documents, so they rank like Documents.
    static func isUserCloudFolder(parentPath: String, name: String) -> Bool {
        guard name == "Mobile Documents" || name == "CloudStorage", parentPath.hasSuffix("/Library") else { return false }
        return isHomeFolder(String(parentPath.dropLast(8)))
    }

    func isLowPriorityDirectory(parentPath: String, name: String) -> Bool {
        if parentPath == "/" && ScanRules.lowPriorityTopLevel.contains(name) { return true }
        if name == "Library" && ScanRules.isHomeFolder(parentPath) { return true }
        return ScanRules.lowPriorityNames.contains(name)
    }

    /// Whether the scanner should list this folder's contents.
    func shouldDescend(path: String, name: String, parentPath: String, flags: UInt8) -> Bool {
        if flags & EntryFlags.mountPoint.rawValue != 0 { return false }
        if excluded.contains(path) { return false }
        if !deferred.isEmpty && deferred.contains(path) { return false }
        if !hasFullDiskAccess {
            // Listing other apps' containers without Full Disk Access makes
            // macOS show a permission prompt for each app.
            if (name == "Containers" || name == "Group Containers") && parentPath.hasSuffix("/Library")
                && ScanRules.isHomeFolder(String(parentPath.dropLast(8))) {
                return false
            }
        }
        return true
    }

    static func hasPackageExtension(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let dot = name.lastIndex(of: UInt8(ascii: ".")), dot > 0, dot < name.count - 1 else { return false }
        let ext = String(decoding: UnsafeBufferPointer(rebasing: name[(dot + 1)...]), as: UTF8.self).lowercased()
        return packageExtensions.contains(ext)
    }
}

/// The contents of one folder, prepared outside the lock.
struct ListedBlock {
    var entries: [IndexEntry] = []   // nameOff / foldOff relative to the block buffers
    var names: [UInt8] = []
    var folded: [UInt8] = []
    /// Folders to list next: (position in `entries`, name).
    var subdirectories: [(Int, String)] = []

    init() {}

    /// Builds a block from a directory listing.
    init(listing: inout cfs_listing, parent: Int32, parentPath: String, parentFlags: UInt8, rules: ScanRules) {
        let n = listing.count
        guard n > 0, listing.names != nil else { return }
        entries.reserveCapacity(n)
        names.reserveCapacity(listing.names_len)
        folded.reserveCapacity(listing.names_len)

        let parentLow = parentFlags & (EntryFlags.lowPriority.rawValue | EntryFlags.package.rawValue) != 0
        let parentHiddenTree = parentFlags & EntryFlags.hiddenTree.rawValue != 0
        let namesBase = UnsafeRawPointer(listing.names!).assumingMemoryBound(to: UInt8.self)

        for k in 0..<n {
            let ce = listing.entries[k]
            let nb = UnsafeBufferPointer(start: namesBase + Int(ce.name_off), count: Int(ce.name_len))
            let nameOff = names.count
            names.append(contentsOf: nb)
            names.append(0)
            let foldOff = folded.count
            NameFolding.fold(nb, into: &folded)
            let foldLen = folded.count - foldOff
            folded.append(0)

            let hidden = ce.flags & UInt8(CFS_FLAG_HIDDEN) != 0
            var flags: UInt8 = 0
            if hidden { flags |= EntryFlags.hidden.rawValue }
            if hidden || parentHiddenTree { flags |= EntryFlags.hiddenTree.rawValue }
            var low = parentLow || hidden
            var dirName: String?
            if ce.type == UInt8(CFS_TYPE_DIR) {
                let name = String(decoding: nb, as: UTF8.self)
                dirName = name
                if ScanRules.hasPackageExtension(nb) { flags |= EntryFlags.package.rawValue }
                if ce.flags & UInt8(CFS_FLAG_MOUNTPOINT) != 0 { flags |= EntryFlags.mountPoint.rawValue }
                if ScanRules.isUserCloudFolder(parentPath: parentPath, name: name) {
                    low = hidden  // iCloud Drive and OneDrive hold the user's own files
                } else if !low && rules.isLowPriorityDirectory(parentPath: parentPath, name: name) {
                    low = true
                }
            }
            if low { flags |= EntryFlags.lowPriority.rawValue }

            let mtime = UInt32(clamping: max(ce.mtime, 0))
            let ctime = UInt32(clamping: max(ce.crtime, 0))
            entries.append(IndexEntry(parent: parent, nameOff: UInt32(nameOff), foldOff: UInt32(foldOff),
                                      mtime: mtime,
                                      sizeOrChildren: ce.type == UInt8(CFS_TYPE_DIR) ? 0 : ce.size,
                                      ctime: ctime,
                                      nameLen: ce.name_len, foldLen: UInt16(min(foldLen, 0xFFFF)),
                                      kind: ce.type, flags: flags))
            if let name = dirName {
                let path = ScanRules.childPath(parentPath, name)
                if rules.shouldDescend(path: path, name: name, parentPath: parentPath, flags: flags) {
                    subdirectories.append((k, name))
                } else if rules.deferred.contains(path) {
                    // Listed later, once macOS may ask about it. Until then its
                    // contents (and size) are unknown, not empty.
                    entries[entries.count - 1].flags |= EntryFlags.unreadable.rawValue
                }
            }
        }
    }

    /// Appends the block to the index as one contiguous run.
    /// Caller holds the write lock (or owns the index). Returns the first index.
    func append(to index: FileIndex) -> Int {
        let base = index.entries.count
        let nameBase = UInt32(index.names.count)
        let foldBase = UInt32(index.folded.count)
        index.entries.reserveCapacity(base + entries.count)
        for var e in entries {
            e.nameOff += nameBase
            e.foldOff += foldBase
            index.entries.append(e)
        }
        index.names.append(contentsOf: names)
        index.folded.append(contentsOf: folded)
        return base
    }
}

/// Scans whole volumes in parallel and builds a `FileIndex`.
public enum IndexBuilder {
    struct WorkItem {
        var dir: Int32
        var path: String
        var flags: UInt8
    }

    /// Builds a new index. Returns nil if cancelled.
    /// `progress` is called from a worker thread with the number of entries so far.
    public static func build(configuration: IndexConfiguration,
                             threads: Int = max(4, ProcessInfo.processInfo.activeProcessorCount),
                             progress: (@Sendable (Int) -> Void)? = nil,
                             cancel: CancellationFlag? = nil) -> FileIndex? {
        let rules = ScanRules(configuration, deferPrompts: true)
        let index = FileIndex()
        index.configSignature = configuration.signature

        let cond = NSCondition()
        var stack: [WorkItem] = []
        var active = 0
        var lastProgress = 0
        let appendLock = NSLock()

        for root in configuration.roots {
            let path = FileIndex.normalize(path: root)
            let r = index.addRoot(path: path)
            if rules.deferred.contains(path) {
                index.entries[Int(r)].flags |= EntryFlags.unreadable.rawValue
                continue
            }
            stack.append(WorkItem(dir: r, path: path, flags: 0))
        }

        let group = DispatchGroup()
        for _ in 0..<threads {
            group.enter()
            let thread = Thread {
                defer { group.leave() }
                var listing = cfs_listing()
                cfs_listing_init(&listing)
                cfs_set_thread_skip_dataless(1)
                defer { cfs_listing_free(&listing) }

                while true {
                    cond.lock()
                    while stack.isEmpty && active > 0 { cond.wait() }
                    if stack.isEmpty || cancel?.isCancelled == true {
                        stack.removeAll()
                        cond.broadcast()
                        cond.unlock()
                        return
                    }
                    let item = stack.removeLast()
                    active += 1
                    cond.unlock()

                    let err = item.path.withCString { cfs_list_dir($0, &listing) }
                    var children: [WorkItem] = []
                    var total = 0
                    if err == 0 {
                        let block = ListedBlock(listing: &listing, parent: item.dir, parentPath: item.path,
                                                parentFlags: item.flags, rules: rules)
                        appendLock.lock()
                        guard index.hasRoom(entries: block.entries.count, names: block.names.count,
                                            folded: block.folded.count) else {
                            // Full: stop adding rather than overflow 32-bit offsets.
                            index.entries[Int(item.dir)].flags |= EntryFlags.unreadable.rawValue
                            appendLock.unlock()
                            cond.lock()
                            active -= 1
                            cond.broadcast()
                            cond.unlock()
                            continue
                        }
                        let base = block.append(to: index)
                        index.setChildRange(Int(item.dir), start: base, count: block.entries.count)
                        total = index.entries.count
                        appendLock.unlock()
                        children.reserveCapacity(block.subdirectories.count)
                        for (k, name) in block.subdirectories {
                            children.append(WorkItem(dir: Int32(base + k),
                                                     path: ScanRules.childPath(item.path, name),
                                                     flags: block.entries[k].flags))
                        }
                    } else {
                        appendLock.lock()
                        index.entries[Int(item.dir)].flags |= EntryFlags.unreadable.rawValue
                        appendLock.unlock()
                    }

                    cond.lock()
                    stack.append(contentsOf: children)
                    active -= 1
                    var report = 0
                    if total - lastProgress >= 25_000 {
                        lastProgress = total
                        report = total
                    }
                    cond.broadcast()
                    cond.unlock()
                    if report > 0 { progress?(report) }
                }
            }
            thread.stackSize = 1 << 20
            thread.qualityOfService = .utility
            thread.start()
        }
        group.wait()

        if cancel?.isCancelled == true { return nil }
        index.entries.shrinkToFit(slack: 65_536)
        index.names.shrinkToFit(slack: 1 << 20)
        index.folded.shrinkToFit(slack: 1 << 20)
        index.builtAt = Date()
        progress?(index.entries.count)
        return index
    }
}
