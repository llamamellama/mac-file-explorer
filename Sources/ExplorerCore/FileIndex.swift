import Foundation
import CFileScan

public enum EntryKind: UInt8, Sendable {
    case other = 0, file = 1, directory = 2, symlink = 3
}

public struct EntryFlags: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// Removed from disk; kept as a tombstone until the next full rebuild.
    public static let deleted = EntryFlags(rawValue: 1 << 0)
    /// Name starts with "." or the hidden flag is set.
    public static let hidden = EntryFlags(rawValue: 1 << 1)
    /// System, library, hidden or app-internal location. Ranked lower.
    public static let lowPriority = EntryFlags(rawValue: 1 << 2)
    /// A bundle directory such as an .app. Shown as a file.
    public static let package = EntryFlags(rawValue: 1 << 3)
    /// The root of another volume. Not descended into.
    public static let mountPoint = EntryFlags(rawValue: 1 << 4)
    /// Hidden itself or inside a hidden folder.
    public static let hiddenTree = EntryFlags(rawValue: 1 << 5)
    /// A folder the scanner could not list (permissions).
    public static let unreadable = EntryFlags(rawValue: 1 << 6)
}

/// One file or folder. 40 bytes.
/// For folders, `sizeOrChildren` holds the range of their first block of
/// children: low 32 bits = start index, high 32 bits = count.
public struct IndexEntry {
    public var parent: Int32
    public var nameOff: UInt32
    public var foldOff: UInt32
    public var mtime: UInt32
    public var sizeOrChildren: UInt64
    /// Creation time, seconds since 1970.
    public var ctime: UInt32
    public var nameLen: UInt16
    public var foldLen: UInt16
    public var kind: UInt8
    public var flags: UInt8

    @inline(__always) var isDirectory: Bool { kind == EntryKind.directory.rawValue }
    @inline(__always) func has(_ f: EntryFlags) -> Bool { flags & f.rawValue != 0 }
    @inline(__always) var size: UInt64 { isDirectory ? 0 : sizeOrChildren }
}

/// Information about one entry, copied out of the index for the UI.
public struct EntryInfo: Sendable, Hashable {
    public let id: Int32
    public let name: String
    public let path: String
    public let kind: EntryKind
    public let flags: EntryFlags
    public let size: UInt64
    public let modified: Date
    public let created: Date

    public var isDirectory: Bool { kind == .directory }
    public var isPackage: Bool { flags.contains(.package) }
    public var isDeleted: Bool { flags.contains(.deleted) }
    public static func == (a: EntryInfo, b: EntryInfo) -> Bool { a.id == b.id && a.path == b.path }
    public func hash(into h: inout Hasher) { h.combine(id); h.combine(path) }
}

/// The size of everything inside a folder, added up from the index.
/// Hard links count once per name, as in Finder's "Calculate All Sizes".
public struct FolderTotal: Sendable, Equatable {
    public let bytes: UInt64
    public let files: Int
    /// False when part of the folder couldn't be read (protected folders
    /// without Full Disk Access) or is another drive: the real total is larger.
    public let complete: Bool
}

/// An in-memory index of every file and folder name on the scanned volumes.
///
/// All storage lives in a few large buffers. Readers take `lock.read`,
/// writers `lock.write`. Entries are never removed, only tombstoned, so an
/// entry index stays valid for the life of this object.
public final class FileIndex: @unchecked Sendable {
    let entries: RawArray<IndexEntry>
    let names: RawArray<UInt8>
    let folded: RawArray<UInt8>
    /// Children added after a folder's first listing.
    var extraChildren: [Int32: [Int32]] = [:]
    var roots: [Int32] = []
    let lock = ReadWriteLock()
    var deletedCount = 0

    public internal(set) var lastEventId: UInt64 = 0
    public internal(set) var volumeUUID: String = ""
    public internal(set) var configSignature: String = ""
    public internal(set) var builtAt = Date()
    /// Goes up by one every time the index changes.
    public internal(set) var generation: UInt64 = 0

    init(entryCapacity: Int = 1 << 20, nameCapacity: Int = 1 << 24) {
        entries = RawArray(capacity: entryCapacity)
        names = RawArray(capacity: nameCapacity)
        folded = RawArray(capacity: nameCapacity)
    }

    public static var hasFullDiskAccess: Bool { cfs_has_full_disk_access() != 0 }

    // MARK: - Public, locked accessors

    /// Number of live (not deleted) entries.
    public var liveCount: Int { lock.read { entries.count - deletedCount - roots.count } }

    public var totalSlots: Int { lock.read { entries.count } }

    public var tombstoneRatio: Double {
        lock.read { entries.count == 0 ? 0 : Double(deletedCount) / Double(entries.count) }
    }

    public var memoryBytes: Int {
        lock.read { entries.byteCount + names.byteCount + folded.byteCount }
    }

    public func info(_ i: Int32) -> EntryInfo {
        lock.read { infoUnlocked(Int(i)) }
    }

    public func path(of i: Int32) -> String {
        lock.read { pathUnlocked(Int(i)) }
    }

    public func lookup(path: String) -> Int32? {
        lock.read { lookupUnlocked(path: path).found }
    }

    /// True for a folder that's in the index but whose contents were never
    /// listed (for example, one the first scan left for later).
    public func isUnlisted(path: String) -> Bool {
        lock.read {
            guard let d = lookupUnlocked(path: path).found else { return false }
            let e = entries[Int(d)]
            return e.isDirectory && !e.has(.deleted) && childRange(e).isEmpty && extraChildren[d] == nil
        }
    }

    /// Totals for the folders and packages directly inside `path`, keyed by
    /// name (NFC). Nil if the index doesn't have that folder. Each total
    /// comes from the index alone, so no disk is read.
    public func folderTotals(inside path: String) -> [String: FolderTotal]? {
        lock.read {
            guard let d = lookupUnlocked(path: path).found else { return nil }
            let de = entries[Int(d)]
            guard de.isDirectory, !de.has(.deleted) else { return nil }
            var out: [String: FolderTotal] = [:]
            var stack: [Int32] = []
            for c in childrenUnlocked(Int(d)) where entries[Int(c)].isDirectory {
                out[nameUnlocked(Int(c)).precomposedStringWithCanonicalMapping] = totalUnlocked(c, stack: &stack)
            }
            return out
        }
    }

    /// The total for one folder, or nil if the index doesn't have it.
    public func folderTotal(path: String) -> FolderTotal? {
        lock.read {
            guard let d = lookupUnlocked(path: path).found, entries[Int(d)].isDirectory else { return nil }
            var stack: [Int32] = []
            return totalUnlocked(d, stack: &stack)
        }
    }

    func totalUnlocked(_ root: Int32, stack: inout [Int32]) -> FolderTotal {
        var bytes: UInt64 = 0
        var files = 0
        var complete = true
        stack.removeAll(keepingCapacity: true)
        stack.append(root)
        while let d = stack.popLast() {
            let e = entries[Int(d)]
            // A folder macOS wouldn't let us read, or another drive.
            if e.has(.unreadable) || (d != root && e.has(.mountPoint)) { complete = false }
            for c in childRange(e) {
                let ce = entries[c]
                if ce.has(.deleted) { continue }
                if ce.isDirectory { stack.append(Int32(c)) } else { bytes &+= ce.sizeOrChildren; files += 1 }
            }
            if let extra = extraChildren[d] {
                for c in extra {
                    let ce = entries[Int(c)]
                    if ce.has(.deleted) { continue }
                    if ce.isDirectory { stack.append(c) } else { bytes &+= ce.sizeOrChildren; files += 1 }
                }
            }
        }
        return FolderTotal(bytes: bytes, files: files, complete: complete)
    }

    /// Names of the live children of a folder (for tests and diagnostics).
    public func childNames(ofPath path: String) -> [String] {
        lock.read {
            guard let d = lookupUnlocked(path: path).found else { return [] }
            return childrenUnlocked(Int(d)).map { nameUnlocked(Int($0)) }
        }
    }

    // MARK: - Unlocked primitives (caller holds the lock)

    @inline(__always) func childRange(_ e: IndexEntry) -> Range<Int> {
        guard e.isDirectory else { return 0..<0 }
        let start = Int(e.sizeOrChildren & 0xFFFF_FFFF)
        let count = Int(e.sizeOrChildren >> 32)
        return start..<(start + count)
    }

    @inline(__always) func setChildRange(_ i: Int, start: Int, count: Int) {
        entries[i].sizeOrChildren = UInt64(UInt32(start)) | (UInt64(UInt32(count)) << 32)
    }

    func childrenUnlocked(_ d: Int, includeDeleted: Bool = false) -> [Int32] {
        let e = entries[d]
        var out: [Int32] = []
        for c in childRange(e) where includeDeleted || !entries[c].has(.deleted) {
            out.append(Int32(c))
        }
        if let extra = extraChildren[Int32(d)] {
            for c in extra where includeDeleted || !entries[Int(c)].has(.deleted) {
                out.append(c)
            }
        }
        return out
    }

    @inline(__always) func nameBytes(_ i: Int) -> UnsafeBufferPointer<UInt8> {
        let e = entries[i]
        return UnsafeBufferPointer(start: names.base + Int(e.nameOff), count: Int(e.nameLen))
    }

    @inline(__always) func foldedBytes(_ i: Int) -> UnsafeBufferPointer<UInt8> {
        let e = entries[i]
        return UnsafeBufferPointer(start: folded.base + Int(e.foldOff), count: Int(e.foldLen))
    }

    func nameUnlocked(_ i: Int) -> String {
        String(decoding: nameBytes(i), as: UTF8.self)
    }

    /// The path of anything deleted: nothing can be inside /dev/null.
    public static let gonePath = "/dev/null/deleted"

    func pathUnlocked(_ i: Int) -> String {
        var chain: [Int] = []
        var cur = i
        while cur >= 0 {
            // A deleted entry's name has been cleared, so its path would come
            // out as the folder it was in. Give one that can't exist, so
            // nothing done with it can reach that folder.
            if entries[cur].has(.deleted) { return FileIndex.gonePath }
            chain.append(cur)
            cur = Int(entries[cur].parent)
        }
        guard let root = chain.last else { return "" }
        var path = nameUnlocked(root)
        for idx in chain.dropLast().reversed() {
            if !path.hasSuffix("/") { path += "/" }
            path += nameUnlocked(idx)
        }
        return path
    }

    func infoUnlocked(_ i: Int) -> EntryInfo {
        let e = entries[i]
        return EntryInfo(
            id: Int32(i),
            name: nameUnlocked(i),
            path: pathUnlocked(i),
            kind: EntryKind(rawValue: e.kind) ?? .other,
            flags: EntryFlags(rawValue: e.flags),
            size: e.size,
            modified: Date(timeIntervalSince1970: TimeInterval(e.mtime)),
            created: Date(timeIntervalSince1970: TimeInterval(e.ctime))
        )
    }

    /// Finds the entry for an absolute path. When it is missing, also returns
    /// the deepest folder that exists and the components that don't.
    /// `exact` matches names byte for byte only (for updates from disk);
    /// otherwise a folded match is accepted too (for paths people type).
    /// `cache` speeds up repeated lookups in big folders within one refresh.
    func lookupUnlocked(path rawPath: String, exact: Bool = false, cache: ChildNameCache? = nil)
        -> (found: Int32?, deepest: Int32?, deepestPath: String, missing: [String]) {
        let path = FileIndex.normalize(path: rawPath)
        // Pick the root with the longest matching prefix.
        var best: (root: Int32, name: String)?
        for r in roots {
            let name = nameUnlocked(Int(r))
            let matches = name == "/" || path == name || path.hasPrefix(name + "/")
            if matches, name.count > (best?.name.count ?? -1) { best = (r, name) }
        }
        guard let (root, rootName) = best else { return (nil, nil, "", []) }
        let remainder = rootName == "/" ? path : String(path.dropFirst(rootName.count))
        let comps = remainder.split(separator: "/").map(String.init)
        var cur = root
        var curPath = rootName
        for (k, comp) in comps.enumerated() {
            guard let child = findChild(Int(cur), named: comp, exact: exact, cache: cache) else {
                return (nil, cur, curPath, Array(comps[k...]))
            }
            cur = child
            curPath = curPath == "/" ? "/" + comp : curPath + "/" + comp
        }
        return (cur, cur, curPath, [])
    }

    func findChild(_ d: Int, named name: String, exact: Bool = false, cache: ChildNameCache? = nil) -> Int32? {
        let target = Array(name.utf8)
        // Big folders: look the name up in a map built once, not one by one.
        if let cache, childRange(entries[d]).count + (extraChildren[Int32(d)]?.count ?? 0) > 256 {
            let map = cache.map(for: Int32(d)) {
                var m: [Data: Int32] = [:]
                for c in childrenUnlocked(d) {
                    let nb = nameBytes(Int(c))
                    m[Data(nb)] = c
                }
                return m
            }
            if let hit = map[Data(target)] { return hit }
            if exact { return nil }
        }
        let children = childrenUnlocked(d)
        for c in children {
            let nb = nameBytes(Int(c))
            if nb.count == target.count, memcmp(nb.baseAddress!, target, target.count) == 0 {
                return c
            }
        }
        if exact { return nil }
        // Fall back to a folded comparison (Unicode form or case differs).
        let foldedTarget = NameFolding.fold(name)
        for c in children {
            let fb = foldedBytes(Int(c))
            if fb.count == foldedTarget.count, memcmp(fb.baseAddress!, foldedTarget, foldedTarget.count) == 0 {
                return c
            }
        }
        return nil
    }

    /// Marks an entry and everything below it as deleted.
    func markDeletedSubtree(_ i: Int) {
        var stack = [i]
        while let x = stack.popLast() {
            var e = entries[x]
            if e.has(.deleted) { continue }
            e.flags |= EntryFlags.deleted.rawValue
            entries[x] = e
            deletedCount += 1
            // Forget the name too, so a deleted file's name isn't kept in the
            // saved index. Offsets stay put; only the bytes are cleared.
            memset(names.base + Int(e.nameOff), 0, Int(e.nameLen))
            memset(folded.base + Int(e.foldOff), 0, Int(e.foldLen))
            if e.isDirectory {
                stack.append(contentsOf: childrenUnlocked(x).map { Int($0) })
            }
        }
    }

    /// Whether more entries and names still fit. Offsets are 32-bit and entry
    /// numbers are Int32, so the index stops growing (it doesn't crash) when
    /// a huge or hostile set of names would pass those limits.
    func hasRoom(entries extra: Int, names nameBytes: Int, folded foldBytes: Int) -> Bool {
        let limit = Int(UInt32.max) - (1 << 20)
        return entries.count + extra < Int(Int32.max) - 1024
            && names.count + nameBytes < limit && folded.count + foldBytes < limit
    }

    /// Appends one entry. Caller holds the write lock (or owns the index).
    @discardableResult
    func appendEntry(name: UnsafeBufferPointer<UInt8>, folded foldedName: [UInt8], parent: Int32,
                     kind: UInt8, flags: UInt8, size: UInt64, mtime: UInt32, ctime: UInt32) -> Int32 {
        let idx = Int32(entries.count)
        let nameOff = UInt32(names.count)
        if let p = name.baseAddress { names.append(contentsOf: p, count: name.count) }
        names.append(0)
        let foldOff = UInt32(folded.count)
        folded.append(contentsOf: foldedName)
        folded.append(0)
        entries.append(IndexEntry(parent: parent, nameOff: nameOff, foldOff: foldOff, mtime: mtime,
                                  sizeOrChildren: kind == EntryKind.directory.rawValue ? 0 : size, ctime: ctime,
                                  nameLen: UInt16(name.count), foldLen: UInt16(min(foldedName.count, 0xFFFF)),
                                  kind: kind, flags: flags))
        return idx
    }

    /// Adds a root folder such as "/" or "/Volumes/Backup".
    func addRoot(path: String) -> Int32 {
        var bytes = Array(path.utf8)
        let idx = bytes.withUnsafeMutableBufferPointer { buf in
            appendEntry(name: UnsafeBufferPointer(buf), folded: NameFolding.fold(path), parent: -1,
                        kind: EntryKind.directory.rawValue, flags: 0, size: 0, mtime: 0, ctime: 0)
        }
        roots.append(idx)
        return idx
    }

    /// Paths from FSEvents can come through the data volume's mount point.
    static func normalize(path: String) -> String {
        var p = path
        let dataPrefix = "/System/Volumes/Data"
        if p == dataPrefix { p = "/" }
        else if p.hasPrefix(dataPrefix + "/") { p = String(p.dropFirst(dataPrefix.count)) }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p.isEmpty ? "/" : p
    }
}

/// Name-to-child maps for big folders, built on first use during one refresh
/// and dropped when that folder changes.
final class ChildNameCache {
    private var maps: [Int32: [Data: Int32]] = [:]

    func map(for folder: Int32, build: () -> [Data: Int32]) -> [Data: Int32] {
        if let m = maps[folder] { return m }
        let m = build()
        maps[folder] = m
        return m
    }

    func invalidate(_ folder: Int32) { maps[folder] = nil }
}
