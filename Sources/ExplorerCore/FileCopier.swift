import CFileScan
import Darwin
import Foundation

/// Copies files and folders, reporting bytes as it goes.
///
/// - A copy is made in a private folder next to where it's going and moved
///   into place once it's done. So a half-finished copy never has a real
///   name, cleaning up can only remove what was made here, and something
///   that takes the name in the meantime is never touched.
/// - A file that can't be copied is skipped and listed, so one bad file
///   doesn't stop the job. Its half-written copy is removed.
/// - Stopping takes effect within one block of data, even inside a big file,
///   and removes the unfinished copy.
/// - On APFS, files are cloned when possible, which is instant and takes no
///   extra space.
/// - Symbolic links are copied as links, never followed.
public final class FileCopier: @unchecked Sendable {
    public struct Skipped: Sendable, Equatable {
        public let path: String
        public let reason: String
    }

    /// Bytes finished so far, across every copy this copier made.
    public private(set) var bytesDone: UInt64 = 0
    public private(set) var skipped: [Skipped] = []

    private let cancel: CancellationFlag?
    private let onProgress: ((UInt64) -> Void)?
    private var currentFileBytes: UInt64 = 0
    private var lastReport: UInt64 = 0
    private var stopped = false

    /// `onProgress` gets the bytes done so far, at most every 0.1 s, on the
    /// copying thread.
    public init(cancel: CancellationFlag? = nil, onProgress: ((UInt64) -> Void)? = nil) {
        self.cancel = cancel
        self.onProgress = onProgress
    }

    public enum Outcome: Equatable {
        /// Everything was copied.
        case complete
        /// Copied, except the files now in `skipped`.
        case partial
        /// Stopped before the end; nothing is left at the destination.
        case stopped
    }

    public struct CopyError: LocalizedError {
        public let code: Int32
        public var errorDescription: String? { String(cString: strerror(code)) }
    }

    /// Copies `source` to `destination`. Throws, and touches nothing, if
    /// something has that name, even if it appears while copying.
    public func copy(_ source: String, to destination: String) throws -> Outcome {
        if SafeFile.exists(destination) { throw CopyError(code: EEXIST) }
        do {
            return try copy(source, into: (destination as NSString).deletingLastPathComponent) { staged, _ in
                _ = try SafeFile.placeCopy(staged, tries: 1) { _ in destination }
            }
        } catch let e as POSIXError {
            throw CopyError(code: e.code.rawValue)
        }
    }

    /// Copies `source` into a private folder in `folder`, then calls `place`
    /// with the finished copy, and whether anything is missing from it, to
    /// move it where it goes. Whatever `place` doesn't move is removed. `place`
    /// isn't called if the copy stopped.
    /// With `expected`, only if the source is still that item.
    public func copy(_ source: String, expected: SafeFile.Identity? = nil, into folder: String, place: (_ staged: SafeFile.Held, _ partial: Bool) throws -> Void) throws -> Outcome {
        let stage: SafeFile.Stage
        do { stage = try SafeFile.Stage(in: folder) } catch let e as POSIXError { throw CopyError(code: e.code.rawValue) }
        defer {
            stage.remove()
        }
        let staged = stage.held((source as NSString).lastPathComponent)
        // By its real path, so a link on the way can be told from one put
        // there while copying.
        let outcome = try copyInStage(SafeFile.realLocation(source), expected, to: staged)
        if outcome != .stopped { try place(staged, outcome == .partial) }
        return outcome
    }

    /// Copies `source` into a folder of a stage.
    func copy(_ source: String, expected: SafeFile.Identity?, as name: String, in folder: SafeFile.Stage.Folder) throws -> Outcome {
        try copyInStage(SafeFile.realLocation(source), expected, to: SafeFile.Held(name, in: folder))
    }

    /// Copies from open folders, never by path below the item itself: each
    /// folder and file is opened from the folder it's in, refusing links. So
    /// if another program swaps a folder for a link while this runs, the
    /// copy can't be made to hold something that program couldn't read.
    private func copyInStage(_ source: String, _ expected: SafeFile.Identity?, to staged: SafeFile.Held) throws -> Outcome {
        _ = SafeFile.moreOpenFiles
        let src = source as NSString
        let from = open(src.deletingLastPathComponent, SafeFile.search)
        guard from >= 0 else { throw CopyError(code: errno) }
        defer { close(from) }
        stopped = false
        currentFileBytes = 0
        let before = skipped.count
        var st = stat()
        guard fstatat(from, src.lastPathComponent, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw CopyError(code: errno) }
        if let expected, SafeFile.Identity(st) != expected { throw SafeFile.Refusal.changed }
        let isFolder = (st.st_mode & S_IFMT) == S_IFDIR
        let code = copyItem(src.lastPathComponent, in: from, as: staged.name, in: staged.dir, path: source)
        if stopped || cancel?.isCancelled == true { return .stopped }
        // The item itself couldn't be copied: nothing usable is left.
        if code != 0 || (!isFolder && skipped.count > before) {
            skipped.removeSubrange(before...)
            throw CopyError(code: code == 0 ? EIO : code)
        }
        currentFileBytes = 0
        report(force: true)
        return skipped.count > before ? .partial : .complete
    }

    private func skip(_ path: String, _ code: Int32) {
        skipped.append(Skipped(path: path, reason: String(cString: strerror(code))))
    }

    /// A folder being copied: both open, with the names still to do.
    private final class Level {
        let stream: UnsafeMutablePointer<DIR>
        let dst: Int32
        let st: stat
        let path: String
        var names: [String] = []
        var src: Int32 { dirfd(stream) }
        init(_ stream: UnsafeMutablePointer<DIR>, _ dst: Int32, _ st: stat, _ path: String) {
            self.stream = stream
            self.dst = dst
            self.st = st
            self.path = path
        }
        deinit { closedir(stream); close(dst) }
    }

    /// Copies one item. Returns 0, or why it couldn't be copied at all; what
    /// couldn't be copied inside a folder goes in `skipped`.
    private func copyItem(_ name: String, in from: Int32, as newName: String, in to: Int32, path: String) -> Int32 {
        // A list, not a function that calls itself: a background thread's
        // stack is small, and folders can be nested very deep.
        var levels: [Level] = []
        let code = copyOne(name, in: from, as: newName, in: to, path: path, &levels)
        while let l = levels.last, !stopped {
            guard let n = l.names.popLast() else {
                finish(l)
                levels.removeLast()
                continue
            }
            let sub = l.path + "/" + n
            let code = levels.count >= SafeFile.deepest ? ENAMETOOLONG : copyOne(n, in: l.src, as: n, in: l.dst, path: sub, &levels)
            if code != 0 && !stopped { skip(sub, code) }
        }
        return stopped ? ECANCELED : code
    }

    /// Copies a file or link; a folder is made and added to `levels`.
    private func copyOne(_ name: String, in from: Int32, as newName: String, in to: Int32, path: String, _ levels: inout [Level]) -> Int32 {
        if cancel?.isCancelled == true { stopped = true; return ECANCELED }
        var st = stat()
        guard fstatat(from, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return errno }
        SafeFile.willOpen(name)
        switch st.st_mode & S_IFMT {
        case S_IFDIR: return openFolder(name, st, in: from, as: newName, in: to, path: path, &levels)
        case S_IFLNK: return copyLink(name, in: from, as: newName, in: to, path: path)
        case S_IFREG: return copyFile(name, st, in: from, as: newName, in: to)
        default: return ENOTSUP  // sockets, pipes and devices
        }
    }

    private func openFolder(_ name: String, _ st: stat, in from: Int32, as newName: String, in to: Int32, path: String, _ levels: inout [Level]) -> Int32 {
        let src = openat(from, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard src >= 0 else { return errno }
        guard let d = fdopendir(src) else { let e = errno; close(src); return e }
        var opened = stat()
        guard fstat(src, &opened) == 0, opened.st_ino == st.st_ino, opened.st_dev == st.st_dev else { closedir(d); return ESTALE }
        guard mkdirat(to, newName, 0o700) == 0 else { let e = errno; closedir(d); return e }
        let dst = openat(to, newName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dst >= 0 else { let e = errno; closedir(d); return e }
        let level = Level(d, dst, st, path)
        // Where macOS keeps a file's extended attributes in "._name", those
        // come with "name". Anywhere else, and if it's some other file,
        // "._name" is copied like any file, and listed if it can't be.
        let plain = SafeFile.keepsAttributesWithFiles(src)
        errno = 0
        while let e = readdir(d) {
            let n = SafeFile.name(of: e)
            if n != "." && n != "..", plain || !SafeFile.holdsAttributes(n, in: src) { level.names.append(n) }
            errno = 0
        }
        if errno != 0 { skip(path, errno) }
        // Taken from the end, so "._name" comes after "name".
        level.names = level.names.filter { $0.hasPrefix("._") } + level.names.filter { !$0.hasPrefix("._") }
        levels.append(level)
        return 0
    }

    /// Last, so adding the contents doesn't change the dates, and a
    /// read-only folder can be filled.
    private func finish(_ l: Level) {
        if fcopyfile(l.src, l.dst, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0 {
            let code = errno
            fchmod(l.dst, l.st.st_mode & 0o1777)
            // Its tags or comments may be missing, so it isn't a full copy.
            if code != ENOTSUP { skip(l.path, code) }
        }
    }

    private func copyLink(_ name: String, in from: Int32, as newName: String, in to: Int32, path: String) -> Int32 {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        guard readlinkat(from, name, &buf, Int(PATH_MAX)) >= 0 else { return errno }
        guard symlinkat(buf, to, newName) == 0 else { return errno }
        let src = openat(from, name, O_RDONLY | O_SYMLINK | O_CLOEXEC), dst = openat(to, newName, O_RDONLY | O_SYMLINK | O_CLOEXEC)
        defer {
            if src >= 0 { close(src) }
            if dst >= 0 { close(dst) }
        }
        guard src >= 0, dst >= 0 else { return errno }
        if fcopyfile(src, dst, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0, errno != ENOTSUP { skip(path, errno) }
        return 0
    }

    private func copyFile(_ name: String, _ st: stat, in from: Int32, as newName: String, in to: Int32) -> Int32 {
        let src = openat(from, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard src >= 0 else { return errno }
        defer { close(src) }
        var opened = stat()
        guard fstat(src, &opened) == 0, opened.st_ino == st.st_ino, opened.st_dev == st.st_dev,
              (opened.st_mode & S_IFMT) == S_IFREG else { return ESTALE }
        var code: Int32 = 0
        // A clone is instant and takes no space, on one APFS drive.
        if fclonefileat(src, to, newName, UInt32(CLONE_ACL)) != 0 {
            if errno == EEXIST { return EEXIST }  // another item's copy: leave it
            let dst = openat(to, newName, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard dst >= 0 else { return errno }
            code = copyData(src, dst)
            close(dst)
            if code != 0 {
                unlinkat(to, newName, 0)  // the one just made here, half-written
                return code
            }
        }
        // A copy never runs as someone else.
        if opened.st_mode & (S_ISUID | S_ISGID) != 0 { fchmodat(to, newName, opened.st_mode & 0o1777, AT_SYMLINK_NOFOLLOW) }
        bytesDone &+= UInt64(max(opened.st_size, 0))
        currentFileBytes = 0
        report(force: false)
        return 0
    }

    private func copyData(_ src: Int32, _ dst: Int32) -> Int32 {
        guard let state = copyfile_state_alloc() else { return ENOMEM }
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            guard let ctx else { return COPYFILE_CONTINUE }
            let me = Unmanaged<FileCopier>.fromOpaque(ctx).takeUnretainedValue()
            if me.cancel?.isCancelled == true {
                me.stopped = true
                return COPYFILE_QUIT
            }
            var copied: off_t = 0
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS, let state,
               copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
                me.currentFileBytes = UInt64(max(copied, 0))
                me.report(force: false)
            }
            return stage == COPYFILE_ERR ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(self).toOpaque())
        if fcopyfile(src, dst, state, copyfile_flags_t(COPYFILE_ALL)) != 0 { return errno == 0 ? EIO : errno }
        return stopped ? ECANCELED : 0
    }

    private var lastReportTime: UInt64 = 0

    private func report(force: Bool) {
        guard let onProgress else { return }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if !force && now - lastReportTime < 100_000_000 { return }
        lastReportTime = now
        let total = bytesDone &+ currentFileBytes
        if total != lastReport || force {
            lastReport = total
            onProgress(total)
        }
    }

    /// How many items in `path` (the item itself included) are only in the
    /// cloud, so copying them would download them. Finding out downloads
    /// nothing: a folder that's only in the cloud counts once and isn't
    /// looked into.
    public static func cloudOnlyCount(of path: String, limit: Int = .max, cancel: CancellationFlag? = nil) -> Int {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if Dataless.check(st) { return 1 }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return 0 }
        return Dataless.withoutDownloading {
            guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil,
                                                         options: [], errorHandler: { _, _ in true }) else { return 0 }
            var count = 0, seen = 0
            for case let u as URL in e {
                seen += 1
                if seen > limit || cancel?.isCancelled == true { break }
                var s = stat()
                guard lstat(u.path, &s) == 0, Dataless.check(s) else { continue }
                count += 1
                if (s.st_mode & S_IFMT) == S_IFDIR { e.skipDescendants() }
            }
            return count
        }
    }

    /// The total size of the files under `path`, without following links.
    /// Used to show progress before a copy starts.
    public static func totalSize(of path: String, index: FileIndex? = nil, cancel: CancellationFlag? = nil) -> UInt64 {
        if cancel?.isCancelled == true { return 0 }
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR { return UInt64(max(st.st_size, 0)) }
        if let t = index?.folderTotal(path: path), t.complete { return t.bytes }
        var total: UInt64 = 0
        let url = URL(fileURLWithPath: path)
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                     options: [], errorHandler: { _, _ in true }) else { return 0 }
        for case let u as URL in e {
            if cancel?.isCancelled == true { break }
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total &+= UInt64(max(v?.fileSize ?? 0, 0)) }
        }
        return total
    }
}

/// Files and folders a cloud service keeps only online ("dataless"): their
/// name is on disk, their contents or listing come down when first read.
public enum Dataless {
    public static let flag: UInt32 = 0x4000_0000  // SF_DATALESS

    public static func check(_ st: stat) -> Bool { st.st_flags & flag != 0 }

    /// Runs `body` with this thread downloading nothing: reading a folder
    /// that's only in the cloud fails instead of fetching its listing. The
    /// body must not wait for anything that could move it to another thread.
    public static func withoutDownloading<T>(_ body: () throws -> T) rethrows -> T {
        cfs_set_thread_skip_dataless(1)
        defer { cfs_set_thread_skip_dataless(0) }
        return try body()
    }
}
