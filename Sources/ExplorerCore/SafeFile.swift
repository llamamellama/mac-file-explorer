import Darwin
import Foundation

/// The only code in the app that moves, replaces or deletes files. Everything
/// else goes through here; `scripts/check-file-safety.py`, run with the
/// tests, fails if any other file calls the system directly.
///
/// The rules it keeps:
/// - A move never replaces anything. The file system enforces that in the
///   same step as the move; there's no "is the name free?" check that
///   something else can slip in behind.
/// - Unfinished work happens in a private folder made for it (`Stage`).
///   Cleaning up removes that folder and nothing else.
/// - An original is deleted after a move to another drive only if every
///   file in it was copied and none changed since (`removeOriginal`).
/// - Undo and delete act on an item only if it's still the same item
///   (`Identity`), not on whatever has its name now.
/// - Essential folders and whole drives are never deleted.
public enum SafeFile {
    #if DEBUG
    /// Tests put a trap here: called with an item's name just before it's
    /// opened to be deleted or copied, when another program could swap it.
    nonisolated(unsafe) static var aboutToOpen: ((String) -> Void)?
    #endif

    static func willOpen(_ name: String) {
        #if DEBUG
        aboutToOpen?(name)
        #endif
    }

    /// Working from open folders takes one or two open files for each level
    /// of folders; apps start with a limit of 256.
    static let moreOpenFiles: Void = {
        var l = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &l) == 0, l.rlim_cur < 8192 else { return }
        l.rlim_cur = min(8192, l.rlim_max)
        setrlimit(RLIMIT_NOFILE, &l)
    }()

    /// Opens a folder to reach what's in it, even if it can't be listed.
    static let search = O_DIRECTORY | O_EXEC | O_CLOEXEC

    // MARK: - Identity

    /// Which item a path leads to right now: its drive, file number and
    /// creation time (a file number can be used again once a file is gone).
    /// For a symbolic link, the link itself.
    public struct Identity: Hashable, Sendable, Codable {
        let dev: dev_t
        let ino: ino_t
        let type: mode_t
        let bornSec: Int
        let bornNsec: Int

        init(_ st: stat) {
            dev = st.st_dev
            ino = st.st_ino
            type = st.st_mode & S_IFMT
            bornSec = st.st_birthtimespec.tv_sec
            bornNsec = st.st_birthtimespec.tv_nsec
        }
    }

    public static func identity(_ path: String) -> Identity? {
        guard isWhole(path) else { return nil }
        var st = stat()
        return lstat(path, &st) == 0 ? Identity(st) : nil
    }

    /// The system reads a path only up to a 0 character, so ".../Folder/\0"
    /// would mean the folder itself. Such a path means nothing here.
    static func isWhole(_ path: String) -> Bool { !path.isEmpty && !path.utf8.contains(0) }

    /// Whether anything has this name, including a broken symbolic link
    /// (which FileManager.fileExists calls missing).
    public static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    public static func isFolder(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func error(_ code: Int32, _ path: String) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO, userInfo: [NSFilePathErrorKey: path])
    }

    public static func isNameTaken(_ error: any Error) -> Bool { (error as? POSIXError)?.code == .EEXIST }

    // MARK: - Moving

    /// Moves or renames an item on one drive. If anything already has the new
    /// name, it throws EEXIST and touches neither. A name that differs only
    /// in capitals or accent form, on a drive that ignores them, is changed
    /// in place.
    public static func move(_ from: String, to: String) throws {
        guard isWhole(from), isWhole(to) else { throw error(EINVAL, from) }
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        if code == ENOENT, exists(from) {
            let ns = from as NSString
            for name in otherSpellings(ns.lastPathComponent) {
                if renamex_np(ns.deletingLastPathComponent + "/" + name, to, UInt32(RENAME_EXCL)) == 0 { return }
            }
        }
        switch code {
        case EEXIST:
            guard isRespelling(from, to) else { throw error(code, to) }
            guard renameAnySpelling(from, to) else { throw error(errno, to) }
        case ENOTSUP, EINVAL:
            // Drives such as FAT, exFAT and some network shares can't do an
            // exclusive rename.
            try moveOntoPlaceholder(from, to: to)
        default:
            throw error(code, code == ENOENT ? from : to)
        }
    }

    /// A name with accents written the other ways: FAT and exFAT may list
    /// "é" as one character but act on it only as two, or the reverse.
    private static func otherSpellings(_ name: String) -> [String] {
        [name.precomposedStringWithCanonicalMapping, name.decomposedStringWithCanonicalMapping]
            .filter { Array($0.utf8) != Array(name.utf8) }
    }

    /// `rename`, for an item that's there but may need its name spelled
    /// another way.
    private static func renameAnySpelling(_ from: String, _ to: String) -> Bool {
        if rename(from, to) == 0 { return true }
        guard errno == ENOENT, exists(from) else { return false }
        let ns = from as NSString
        for name in otherSpellings(ns.lastPathComponent) where rename(ns.deletingLastPathComponent + "/" + name, to) == 0 { return true }
        return false
    }

    /// Removes a name from an open folder. False, with errno, if it's still
    /// there. (See `otherSpellings`.)
    private static func unlinkName(_ dir: Int32, _ name: String, _ flags: Int32 = 0) -> Bool {
        if unlinkat(dir, name, flags) == 0 { return true }
        guard errno == ENOENT else { return false }
        for other in otherSpellings(name) where unlinkat(dir, other, flags) == 0 { return true }
        var st = stat()
        if fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0 { errno = EIO; return false }
        return true
    }

    /// The new name finds the item itself: the same folder, the same item,
    /// and the names are the same but for capitals or accent form. (Two hard
    /// links to one file are the same item with different names; those must
    /// not count.)
    private static func isRespelling(_ from: String, _ to: String) -> Bool {
        guard let a = identity(from), a == identity(to) else { return false }
        let f = from as NSString, t = to as NSString
        guard identity(f.deletingLastPathComponent) == identity(t.deletingLastPathComponent) else { return false }
        func plain(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
        return plain(f.lastPathComponent) == plain(t.lastPathComponent)
    }

    /// For drives with no exclusive rename: take the name first by creating
    /// an empty item, which fails if anything has it, then rename onto that.
    /// A folder can only be renamed onto an empty folder, so nothing in it
    /// can be lost; for a file, the placeholder is checked to be still ours
    /// and still empty.
    static func moveOntoPlaceholder(_ from: String, to: String) throws {
        var st = stat()
        guard lstat(from, &st) == 0 else { throw error(errno, from) }
        if exists(to) {
            guard isRespelling(from, to) else { throw error(EEXIST, to) }
            guard renameAnySpelling(from, to) else { throw error(errno, to) }
            return
        }
        if (st.st_mode & S_IFMT) == S_IFDIR {
            guard mkdir(to, 0o700) == 0 else { throw error(errno, to) }
            guard renameAnySpelling(from, to) else {
                let code = errno
                rmdir(to)  // fails, and leaves it, unless it's empty
                throw error(code, to)
            }
            return
        }
        let fd = open(to, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw error(errno, to) }
        var mine = stat()
        fstat(fd, &mine)
        close(fd)
        var now = stat()
        guard lstat(to, &now) == 0, now.st_ino == mine.st_ino, now.st_dev == mine.st_dev, now.st_size == 0 else {
            throw error(EEXIST, to)
        }
        guard renameAnySpelling(from, to) else {
            let code = errno
            if lstat(to, &now) == 0, now.st_ino == mine.st_ino, now.st_size == 0 { unlink(to) }
            throw error(code, to)
        }
    }

    // MARK: - Creating

    /// Makes an empty file. Fails if anything has the name, a broken link
    /// included, so it can't empty or write through an existing item.
    public static func createEmptyFile(_ path: String) throws {
        let fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw error(errno, path) }
        close(fd)
    }

    /// Whether a folder has nothing in it (but Finder's own notes), or a
    /// file no bytes.
    public static func isEmpty(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return st.st_size == 0 }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
        return names.allSatisfy(isFinderFile)
    }

    /// Writes an alias file under `url`'s name, or, if that's taken, the
    /// same name with a number. Returns where it went.
    public static func writeAlias(_ bookmark: Data, to url: URL) throws -> String {
        let stage = try Stage(in: url.deletingLastPathComponent().path)
        defer { stage.remove() }
        let made = stage.item("alias")
        try URL.writeBookmarkData(bookmark, to: URL(fileURLWithPath: made))
        return try place(made) { $0 == 0 ? url.path : url.path + " \($0 + 1)" }
    }

    /// A private folder for unfinished work, on the same drive as `folder`,
    /// that no other user can look into. Its name starts with a dot, so a
    /// crash leaves at most a hidden folder, never a half-finished item
    /// under a real name.
    public final class Stage: @unchecked Sendable {
        public let path: String
        private let made: Identity

        public init(in folder: String) throws {
            path = (folder as NSString).appendingPathComponent(".mfe-work-\(UUID().uuidString)")
            guard mkdir(path, 0o700) == 0 else { throw SafeFile.error(errno, folder) }
            guard let id = SafeFile.identity(path) else { throw SafeFile.error(errno, path) }
            made = id
        }

        public func item(_ name: String) -> String { (path as NSString).appendingPathComponent(name) }

        /// Removes the folder and whatever is still in it, if it's still
        /// the one made here.
        public func remove() {
            // Copies of locked or read-only items are unlocked first; they
            // were all made by this app.
            try? SafeFile.removeTree(path, expected: made, unlock: true)
        }
    }

    /// Moves an item to `name(0)`, or, each time that name turns out to be
    /// taken, to `name(1)`, `name(2)` …. Returns where it went. A locked item
    /// isn't moved.
    public static func place(_ item: String, tries: Int = 10_000, name: (Int) -> String) throws -> String {
        for n in 0..<tries {
            let target = name(n)
            do {
                try move(item, to: target)
                return target
            } catch let e where isNameTaken(e) {
                continue
            }
        }
        throw error(EEXIST, name(0))
    }

    /// `place` for a copy this app has just made in a stage. The copy of a
    /// locked file is locked, and that of a read-only folder read-only, so
    /// neither could be moved out: it's opened up for the move, then made as
    /// it was. Never for an item the user already had.
    public static func placeCopy(_ staged: String, tries: Int = 10_000, name: (Int) -> String) throws -> String {
        var st = stat()
        guard lstat(staged, &st) == 0 else { throw error(errno, staged) }
        let locks = st.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND)
        let readOnlyFolder = (st.st_mode & S_IFMT) == S_IFDIR && st.st_mode & S_IWUSR == 0
        if locks != 0 { lchflags(staged, st.st_flags & ~locks) }
        // Documents, Desktop and the like have a "nobody may delete this" rule,
        // which their copies get too.
        let rules = acl_get_link_np(staged, ACL_TYPE_EXTENDED)
        if rules != nil, let none = acl_init(1) {
            acl_set_link_np(staged, ACL_TYPE_EXTENDED, none)
            acl_free(UnsafeMutableRawPointer(none))
        }
        defer { if let rules { acl_free(UnsafeMutableRawPointer(rules)) } }
        if readOnlyFolder { chmod(staged, st.st_mode & 0o7777 | S_IRWXU) }
        func restore(_ path: String) {
            if readOnlyFolder { chmod(path, st.st_mode & 0o7777) }
            if let rules { acl_set_link_np(path, ACL_TYPE_EXTENDED, rules) }
            if locks != 0 { lchflags(path, st.st_flags) }
        }
        let target: String
        do { target = try place(staged, tries: tries, name: name) } catch {
            restore(staged)
            throw error
        }
        restore(target)
        return target
    }

    // MARK: - Trash

    /// Moves an item to the Trash and returns where it is there. With
    /// `expected`, only if it's still that item.
    @discardableResult
    public static func trash(_ url: URL, expected: Identity? = nil) throws -> URL? {
        try trash(url, expected: expected) { url in
            var out: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &out)
            return out as URL?
        }
    }

    /// `using` does the moving, so tests needn't touch the real Trash.
    static func trash(_ url: URL, expected: Identity?, using: (URL) throws -> URL?) throws -> URL? {
        try checkMayRemove(url.path)
        if let expected, identity(url.path) != expected { throw Refusal.changed }
        return try using(url)
    }

    /// Deletes everything in one Trash folder for good. It's opened once,
    /// refusing links anywhere on the way, and must be the user's own and on
    /// `drive`; items are then deleted from that open folder. So a drive or
    /// program that puts a link there can't lead it to anything else.
    /// Returns how many items couldn't be deleted. Throws if it can't be read.
    public static func emptyTrash(_ folder: String, drive: String) throws -> Int {
        _ = moreOpenFiles
        var top = stat()
        guard stat(drive, &top) == 0 else { throw error(errno, drive) }
        let fd = open(realLocation(folder), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw error(errno, folder) }
        guard let d = fdopendir(fd) else { close(fd); throw error(EIO, folder) }
        defer { closedir(d) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_uid == getuid(), st.st_dev == top.st_dev else { throw Refusal.changed }
        var failed = 0
        for n in names(in: d) {
            do { try removeEntry(in: fd, n, dev: st.st_dev, unlock: false, path: folder + "/" + n) } catch { failed += 1 }
        }
        return failed
    }

    static func names(in d: UnsafeMutablePointer<DIR>) -> [String] {
        var out: [String] = []
        while let e = readdir(d) {
            let n = name(of: e)
            if n != "." && n != ".." { out.append(n) }
        }
        return out
    }

    // MARK: - Deleting for good

    public enum Refusal: Error, Equatable, Sendable {
        /// A folder the Mac or the user's account depends on, or a drive.
        case essential
        /// Another drive is mounted somewhere inside it.
        case holdsDrive(String)
        /// It isn't the item that was chosen any more.
        case changed
    }

    /// Deletes an item for good, after the user agreed to exactly that item.
    /// A symbolic link is deleted itself, never what it points to.
    public static func deleteForGood(_ path: String, expected: Identity) throws {
        try checkMayRemove(path)
        try removeTree(path, expected: expected, unlock: false)
    }

    /// Removes an item and everything in it, stopping at the first problem.
    ///
    /// It works from open folders, never from paths: each folder is opened
    /// from the one it's in, refusing links, and items are removed from that
    /// open folder. So if another program swaps a folder for a link while
    /// this runs, it can't be led anywhere else. (FileManager.removeItem can.)
    /// It doesn't go into another drive mounted inside.
    private static func removeTree(_ path: String, expected: Identity, unlock: Bool) throws {
        _ = moreOpenFiles
        let real = realLocation(path) as NSString
        let parent = open(real.deletingLastPathComponent, search)
        guard parent >= 0 else { throw error(errno, path) }
        defer { close(parent) }
        var st = stat()
        guard fstatat(parent, real.lastPathComponent, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw error(errno, path) }
        guard Identity(st) == expected else { throw Refusal.changed }
        try removeEntry(in: parent, real.lastPathComponent, dev: st.st_dev, unlock: unlock, path: path)
    }

    private static func removeEntry(in dir: Int32, _ name: String, dev: dev_t, unlock: Bool, path: String) throws {
        var st = stat()
        guard fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw error(errno, path)
        }
        guard st.st_dev == dev else { throw Refusal.holdsDrive(path) }
        if unlock, st.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0 {
            let fd = openat(dir, name, O_RDONLY | O_SYMLINK | O_CLOEXEC)
            if fd >= 0 { fchflags(fd, 0); close(fd) }
        }
        /// Copies of items nobody may delete have that rule too.
        func remove(_ flags: Int32) -> Bool {
            if unlinkName(dir, name, flags) { return true }
            guard unlock, errno == EACCES || errno == EPERM else { return false }
            let fd = openat(dir, name, O_RDONLY | O_SYMLINK | O_CLOEXEC)
            guard fd >= 0, let none = acl_init(1) else { return false }
            acl_set_fd_np(fd, none, ACL_TYPE_EXTENDED)
            acl_free(UnsafeMutableRawPointer(none))
            close(fd)
            return unlinkName(dir, name, flags)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            guard remove(0) else { throw error(errno, path) }
            return
        }
        willOpen(name)
        if unlock { fchmodat(dir, name, 0o700, AT_SYMLINK_NOFOLLOW) }
        let fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw error(errno, path) }
        guard let d = fdopendir(fd) else {
            let code = errno
            close(fd)
            throw error(code, path)
        }
        defer { closedir(d) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_ino == st.st_ino, opened.st_dev == dev else { throw Refusal.changed }
        for n in names(in: d) { try removeEntry(in: dirfd(d), n, dev: dev, unlock: unlock, path: path + "/" + n) }
        guard remove(AT_REMOVEDIR) else { throw error(errno, path) }
    }

    /// Throws if the item must never be deleted, trashed or moved away.
    public static func checkMayRemove(_ path: String) throws {
        guard isWhole(path) else { throw Refusal.changed }
        let real = realLocation(path)
        if isEssential(real, home: NSHomeDirectory()) { throw Refusal.essential }
        // The same folders by any other spelling of their path.
        if let id = identity(path), essentials(home: NSHomeDirectory()).contains(where: { identity($0) == id }) { throw Refusal.essential }
        if isFolder(path), let drive = mountPoints().first(where: { $0.hasPrefix(real + "/") }) { throw Refusal.holdsDrive(drive) }
        if mountPoints().contains(real), isFolder(path) { throw Refusal.essential }
    }

    /// The path with every link on the way resolved, but not the item
    /// itself: a link to Documents is only a link.
    static func realLocation(_ path: String) -> String {
        let ns = path as NSString
        let parent = ns.deletingLastPathComponent
        guard let p = realpath(parent.isEmpty ? "/" : parent, nil) else { return ns.standardizingPath }
        defer { free(p) }
        let dir = String(cString: p)
        let name = ns.lastPathComponent
        if name == "/" || name.isEmpty { return "/" }
        return dir == "/" ? "/" + name : dir + "/" + name
    }

    /// Folders that are never deleted or trashed, whatever is asked.
    static func isEssential(_ real: String, home: String) -> Bool {
        func same(_ a: String, _ b: String) -> Bool {
            a.precomposedStringWithCanonicalMapping.caseInsensitiveCompare(b.precomposedStringWithCanonicalMapping) == .orderedSame
        }
        if essentials(home: home).contains(where: { same($0, real) }) { return true }
        let parent = (real as NSString).deletingLastPathComponent
        // Another account's home folder, a drive, or a cloud service's folder.
        return same(parent, "/Users") || same(parent, "/Volumes") || same(parent, home + "/Library/CloudStorage")
    }

    private static func essentials(home: String) -> [String] {
        let system = ["/", "/Applications", "/Library", "/System", "/Users", "/Users/Shared", "/Volumes", "/bin", "/sbin", "/usr",
                      "/etc", "/var", "/tmp", "/private", "/private/etc", "/private/var", "/private/tmp", "/opt", "/cores", "/dev"]
        let mine = ["", "/Desktop", "/Documents", "/Downloads", "/Library", "/Movies", "/Music", "/Pictures", "/Public",
                    "/Applications", "/.Trash", "/Library/Mobile Documents", "/Library/Mobile Documents/com~apple~CloudDocs",
                    "/Library/CloudStorage"]
        return system + mine.map { home + $0 }
    }

    private static func mountPoints() -> [String] {
        var list: UnsafeMutablePointer<statfs>?
        let n = getmntinfo_r_np(&list, MNT_NOWAIT)
        guard n > 0, let list else { return [] }
        defer { free(list) }
        return (0..<Int(n)).map { i in
            withUnsafeBytes(of: list[i].f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    // MARK: - Removing an original after it was copied

    /// What an item looked like before it was copied: every file and folder
    /// in it.
    public struct Manifest: Sendable {
        struct Entry: Equatable, Sendable {
            let type: mode_t
            let size: Int64
            let ino: ino_t
            let mtime: Int
            let mtimeNs: Int
            let ctime: Int
            let ctimeNs: Int

            /// Equal, leaving out the record's own change time unless `record`.
            func same(as o: Entry, record: Bool) -> Bool {
                type == o.type && size == o.size && ino == o.ino && mtime == o.mtime && mtimeNs == o.mtimeNs
                    && (!record || ctime == o.ctime && ctimeNs == o.ctimeNs)
            }

            init(_ st: stat, stableNumbers: Bool) {
                type = st.st_mode & S_IFMT
                let file = type != S_IFDIR
                size = file ? Int64(st.st_size) : 0
                ino = stableNumbers ? st.st_ino : 0
                mtime = file ? st.st_mtimespec.tv_sec : 0
                mtimeNs = file ? st.st_mtimespec.tv_nsec : 0
                // A cloud file's record changes when copying downloads it.
                let settled = file && !Dataless.check(st)
                ctime = settled ? st.st_ctimespec.tv_sec : 0
                ctimeNs = settled ? st.st_ctimespec.tv_nsec : 0
            }
        }

        public let root: String
        let dev: dev_t
        /// File numbers mean something: not so on some network drives.
        let stableNumbers: Bool
        /// By path below the root; "" is the root itself.
        let entries: [String: Entry]
        /// Files that were only in the cloud when this was taken.
        let cloudOnly: Set<String>

        /// Fails if any folder can't be read, or if part of it is on
        /// another drive, since neither could be checked later.
        public init(_ path: String, cancel: CancellationFlag? = nil) throws {
            var st = stat()
            guard lstat(path, &st) == 0 else { throw SafeFile.error(errno, path) }
            root = path
            dev = st.st_dev
            var fs = statfs()
            stableNumbers = statfs((path as NSString).deletingLastPathComponent, &fs) == 0 && fs.f_flags & UInt32(MNT_LOCAL) != 0
            var found = ["": Entry(st, stableNumbers: stableNumbers)]
            var cloud = Set<String>()
            if Dataless.check(st) { cloud.insert("") }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                var folders = [""]
                while let rel = folders.popLast() {
                    if cancel?.isCancelled == true { throw SafeFile.error(ECANCELED, path) }
                    let dir = rel.isEmpty ? path : path + "/" + rel
                    guard let d = opendir(dir) else { throw SafeFile.error(errno, dir) }
                    defer { closedir(d) }
                    errno = 0
                    while let e = readdir(d) {
                        let name = SafeFile.name(of: e)
                        if name != "." && name != ".." {
                            let sub = rel.isEmpty ? name : rel + "/" + name
                            var s = stat()
                            guard fstatat(dirfd(d), name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { throw SafeFile.error(errno, path + "/" + sub) }
                            guard s.st_dev == dev else { throw Refusal.holdsDrive(path + "/" + sub) }
                            found[sub] = Entry(s, stableNumbers: stableNumbers)
                            if Dataless.check(s) { cloud.insert(sub) }
                            if (s.st_mode & S_IFMT) == S_IFDIR { folders.append(sub) }
                        }
                        errno = 0
                    }
                    guard errno == 0 else { throw SafeFile.error(errno, dir) }
                }
            }
            entries = found
            cloudOnly = cloud
        }
    }

    static func name(of e: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: &e.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) }
        }
    }

    public enum KeptOriginal: Error, Equatable, Sendable {
        /// Something in it was added, changed or removed during the move.
        case changed(String)
        /// Something in it isn't in the copy, or not all of it.
        case notCopied(String)
        /// It couldn't be removed; the copy is complete.
        case couldNotRemove(String, Int32)
    }

    /// Deletes an original after a move to another drive, but only what was
    /// verified: every item must be as it was before copying started and be
    /// in the copy, whole. Then each file is checked once more and removed
    /// one at a time, and folders only once they're empty, so anything saved
    /// there in the meantime stays. Throws `KeptOriginal` otherwise.
    public static func removeOriginal(_ before: Manifest, copiedTo copy: String) throws {
        let now: Manifest
        do { now = try Manifest(before.root) } catch { throw KeptOriginal.changed(before.root) }
        for (rel, entry) in now.entries where !isFinderFile(rel) {
            guard let old = before.entries[rel], matches(old, entry, cloud: before.cloudOnly.contains(rel)) else {
                throw KeptOriginal.changed(full(before.root, rel))
            }
        }
        for rel in before.entries.keys where now.entries[rel] == nil && !isFinderFile(rel) {
            throw KeptOriginal.changed(full(before.root, rel))
        }
        for (rel, entry) in now.entries where !isFinderFile(rel) && !isCompanion(rel, now) {
            var c = stat()
            guard lstat(full(copy, rel), &c) == 0, (c.st_mode & S_IFMT) == entry.type,
                  entry.type != S_IFREG || Int64(c.st_size) == entry.size else {
                throw KeptOriginal.notCopied(full(before.root, rel))
            }
        }
        // Locked items can't be removed; find out before removing anything.
        for (rel, entry) in now.entries {
            if entry.type == S_IFDIR, access(full(before.root, rel), W_OK | X_OK) != 0 {
                throw KeptOriginal.couldNotRemove(full(before.root, rel), errno)
            }
            var s = stat()
            if lstat(full(before.root, rel), &s) == 0, s.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) != 0 {
                throw KeptOriginal.couldNotRemove(full(before.root, rel), EPERM)
            }
        }
        // The copy has to be on the disk itself before the original goes, in
        // case the drive is pulled out.
        sync_volume_np(copy, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)

        let parent = (before.root as NSString).deletingLastPathComponent
        guard access(parent, W_OK | X_OK) == 0 else { throw KeptOriginal.couldNotRemove(before.root, errno) }
        _ = moreOpenFiles
        let fd = open(parent, search)
        guard fd >= 0 else { throw KeptOriginal.couldNotRemove(before.root, errno) }
        defer { close(fd) }
        var linked = Set<ino_t>()
        try removeVerified(in: fd, name: (before.root as NSString).lastPathComponent, rel: "", now, &linked)
    }

    /// "._name": on FAT and exFAT, where macOS keeps the extended attributes
    /// of "name". They're copied with it, and go when it goes.
    private static func isCompanion(_ rel: String, _ m: Manifest) -> Bool {
        let ns = rel as NSString, name = ns.lastPathComponent
        guard name.hasPrefix("._") else { return false }
        let dir = ns.deletingLastPathComponent
        return m.entries[(dir.isEmpty ? "" : dir + "/") + name.dropFirst(2)] != nil
    }

    /// Finder writes these by itself as folders are looked at.
    private static func isFinderFile(_ rel: String) -> Bool { (rel as NSString).lastPathComponent == ".DS_Store" }

    private static func full(_ root: String, _ rel: String) -> String { rel.isEmpty ? root : root + "/" + rel }

    private static func matches(_ a: Manifest.Entry, _ b: Manifest.Entry, cloud: Bool) -> Bool {
        if cloud { return a.type == b.type && a.size == b.size && a.mtime == b.mtime && a.mtimeNs == b.mtimeNs }
        return a == b
    }

    /// Removes one checked item, working from its open parent folder, so a
    /// folder swapped for a link on the way can't lead it anywhere else.
    private static func removeVerified(in dir: Int32, name: String, rel: String, _ m: Manifest, _ linked: inout Set<ino_t>) throws {
        let path = full(m.root, rel)
        var st = stat()
        guard fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT && isCompanion(rel, m) { return }
            throw KeptOriginal.changed(path)
        }
        // Removing one name of a file with several (hard links) updates the
        // record behind the others.
        guard st.st_dev == m.dev, let entry = m.entries[rel],
              entry.same(as: Manifest.Entry(st, stableNumbers: m.stableNumbers), record: !linked.contains(st.st_ino)) else {
            throw KeptOriginal.changed(path)
        }
        guard entry.type == S_IFDIR else {
            if st.st_nlink > 1 { linked.insert(st.st_ino) }
            guard unlinkName(dir, name) else { throw KeptOriginal.couldNotRemove(path, errno) }
            return
        }
        let fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw KeptOriginal.couldNotRemove(path, errno) }
        guard let d = fdopendir(fd) else {
            let code = errno
            close(fd)
            throw KeptOriginal.couldNotRemove(path, code)
        }
        defer { closedir(d) }
        for n in names(in: d) { try removeVerified(in: dirfd(d), name: n, rel: rel.isEmpty ? n : rel + "/" + n, m, &linked) }
        guard unlinkName(dir, name, AT_REMOVEDIR) else {
            throw errno == ENOTEMPTY ? KeptOriginal.changed(path) : KeptOriginal.couldNotRemove(path, errno)
        }
    }
}
