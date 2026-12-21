import Darwin
import Foundation

/// Copies files and folders with copyfile(3), reporting bytes as it goes.
///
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

    /// Copies `source` to `destination`, which must not exist yet.
    public func copy(_ source: String, to destination: String) throws -> Outcome {
        // copyfile would merge into an existing folder; never do that.
        var existing = stat()
        if lstat(destination, &existing) == 0 { throw CopyError(code: EEXIST) }
        var srcStat = stat()
        guard lstat(source, &srcStat) == 0 else { throw CopyError(code: errno) }
        let isFolder = (srcStat.st_mode & S_IFMT) == S_IFDIR
        let skippedBefore = skipped.count
        guard let state = copyfile_state_alloc() else { throw CopyError(code: ENOMEM) }
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, src, dst, ctx in
            guard let ctx else { return COPYFILE_CONTINUE }
            let me = Unmanaged<FileCopier>.fromOpaque(ctx).takeUnretainedValue()
            return me.handle(what: what, stage: stage, state: state, src: src, dst: dst)
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(self).toOpaque())

        stopped = false
        currentFileBytes = 0
        let bytesBefore = bytesDone
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_NOFOLLOW_SRC | COPYFILE_EXCL)
        let rc = copyfile(source, destination, state, flags)
        let err = errno
        if stopped || cancel?.isCancelled == true {
            removeTree(destination)
            return .stopped
        }
        if !isFolder && (rc != 0 || skipped.count > skippedBefore) {
            // A single file that failed: nothing usable is left.
            let code = rc != 0 && err != 0 ? err : EIO
            skipped.removeSubrange(skippedBefore...)
            removeTree(destination)
            throw CopyError(code: code)
        }
        if rc != 0 {
            // A folder: whatever couldn't be copied is in `skipped`. If
            // nothing was recorded, report the error itself.
            if skipped.count == skippedBefore { throw CopyError(code: err == 0 ? EIO : err) }
        }
        // A single file copy sends no per-file callback; count it here.
        if (srcStat.st_mode & S_IFMT) == S_IFREG, bytesDone == bytesBefore {
            bytesDone &+= UInt64(max(srcStat.st_size, 0))
        }
        currentFileBytes = 0
        report(force: true)
        return skipped.count > skippedBefore ? .partial : .complete
    }

    private func handle(what: Int32, stage: Int32, state: copyfile_state_t?, src: UnsafePointer<CChar>?,
                        dst: UnsafePointer<CChar>?) -> Int32 {
        if cancel?.isCancelled == true {
            stopped = true
            return COPYFILE_QUIT
        }
        switch (what, stage) {
        case (COPYFILE_COPY_DATA, COPYFILE_PROGRESS):
            var copied: off_t = 0
            if let state, copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
                currentFileBytes = UInt64(max(copied, 0))
                report(force: false)
            }
        case (COPYFILE_RECURSE_FILE, COPYFILE_FINISH):
            // Cloned files send no progress, so count each file's size here.
            var st = stat()
            if let src, lstat(src, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG { bytesDone &+= UInt64(max(st.st_size, 0)) }
            currentFileBytes = 0
            report(force: false)
        case (_, COPYFILE_ERR):
            let reason = String(cString: strerror(errno))
            let path = src.map { String(cString: $0) } ?? dst.map { String(cString: $0) } ?? "?"
            if !skipped.contains(where: { $0.path == path }) { skipped.append(Skipped(path: path, reason: reason)) }
            // Don't leave a half-written file behind.
            if what == COPYFILE_RECURSE_FILE || what == COPYFILE_COPY_DATA, let dst { unlink(dst) }
            currentFileBytes = 0
            return COPYFILE_SKIP
        default:
            break
        }
        return COPYFILE_CONTINUE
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

    private func removeTree(_ path: String) {
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// The total size of the files under `path`, without following links.
    /// Used to show progress before a copy starts.
    public static func totalSize(of path: String, index: FileIndex? = nil, cancel: CancellationFlag? = nil) -> UInt64 {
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
