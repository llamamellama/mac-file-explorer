import Darwin
import Foundation
import os

/// Compress and Extract, with macOS's own ditto, zip and tar.
///
/// The tools are never given a path to work on, only a folder that's already
/// open as their current folder and files that are already open. So another
/// program that swaps a folder for a link meanwhile can't lead them into one
/// it couldn't reach itself.
public enum Archive {
    public enum Failure: Error, Sendable {
        /// Part of what was chosen couldn't be read.
        case skipped(FileCopier.Skipped)
        /// What the tool said.
        case tool(String)
    }

    public struct Item: Sendable {
        let path: String
        let id: SafeFile.Identity?
        /// The item as it is right now.
        public init(_ path: String) {
            self.path = path
            id = SafeFile.identity(path)
        }
    }

    /// Makes a ZIP archive in `folder` and gives it the first free name.
    /// Returns where it went, or nil if it was stopped.
    public static func compress(_ items: [Item], into folder: String, cancel: CancellationFlag, name: (Int) -> String) throws -> String? {
        // Made in a private folder, then moved to a free name: an archive
        // that's there already is never added to or replaced.
        let stage = try SafeFile.Stage(in: folder)
        defer { stage.remove() }
        let zip = UUID().uuidString + ".zip"
        let out = try stage.makeFile(zip)
        defer { close(out) }
        let held = try items.map { try SafeFile.Held($0.path, expected: $0.id) }
        let ditto = ["-c", "-k", "--sequesterRsrc"]
        var done: Bool
        if held.count == 1, held[0].isFolder {
            // From inside the folder; the archive still has its name.
            let fd = openat(held[0].dir, held[0].name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw SafeFile.error(errno, items[0].path) }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, SafeFile.Identity(st) == items[0].id else { throw SafeFile.Refusal.changed }
            done = try run("/usr/bin/ditto", ditto + ["--keepParent", ".", "-"], in: fd, output: out, cancel: cancel)
        } else if held.count > 1, Set(items.map { ($0.path as NSString).deletingLastPathComponent }).count == 1 {
            // "./" keeps a name that starts with "-" from being an option.
            done = try run("/usr/bin/zip", ["-r", "-y", "-q", "-"] + held.map { "./" + $0.name }, in: held[0].dir, output: out, cancel: cancel)
        } else {
            // Copied into the private folder first (clones on APFS, so they
            // take no extra space), then that is archived.
            let together = try stage.makeFolder("contents")
            let copier = FileCopier(cancel: cancel)
            for i in items {
                let name = freeName((i.path as NSString).lastPathComponent, in: together.fd)
                let outcome = try copier.copy(i.path, expected: i.id, as: name, in: together)
                if outcome == .stopped { return nil }
                if outcome == .partial, let s = copier.skipped.first { throw Failure.skipped(s) }
            }
            done = try run("/usr/bin/ditto", ditto + [".", "-"], in: together.fd, output: out, cancel: cancel)
        }
        guard done else { return nil }
        return try SafeFile.place(stage.held(zip), name: name)
    }

    /// Unpacks an archive into a new folder in `folder`, with the first free
    /// name. Returns where that is, or nil if it was stopped.
    public static func extract(_ archive: Item, into folder: String, cancel: CancellationFlag, name: (Int) -> String) throws -> String? {
        let source = open(archive.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard source >= 0 else { throw SafeFile.error(errno, archive.path) }
        defer { close(source) }
        var st = stat()
        guard fstat(source, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { throw SafeFile.error(EFTYPE, archive.path) }
        // Still the one that was chosen, unless that was a link to it.
        var link = stat()
        if lstat(archive.path, &link) == 0, (link.st_mode & S_IFMT) != S_IFLNK || archive.id?.type != S_IFLNK {
            guard SafeFile.Identity(st) == archive.id else { throw SafeFile.Refusal.changed }
        }
        // Unpacked in a private folder, then moved to a free name, so it
        // can't add to or replace anything that's there, and one that fails
        // half-way leaves nothing behind.
        let stage = try SafeFile.Stage(in: folder)
        defer { stage.remove() }
        let inside = try stage.makeFolder("contents")
        let isZip = (archive.path as NSString).pathExtension.lowercased() == "zip"
        let done = isZip ? try run("/usr/bin/ditto", ["-x", "-k", "-", "."], in: inside.fd, input: source, cancel: cancel)
            : try run("/usr/bin/tar", ["-x", "-f", "-"], in: inside.fd, input: source, cancel: cancel)
        guard done else { return nil }
        return try SafeFile.place(stage.held("contents"), name: name)
    }

    /// "a.txt", or "a (2).txt" and so on if that's there.
    private static func freeName(_ name: String, in dir: Int32) -> String {
        let ns = name as NSString, ext = ns.pathExtension
        var candidate = name, n = 2
        var st = stat()
        while fstatat(dir, candidate, &st, AT_SYMLINK_NOFOLLOW) == 0 {
            candidate = ext.isEmpty ? "\(name) (\(n))" : "\(ns.deletingPathExtension) (\(n)).\(ext)"
            n += 1
        }
        return candidate
    }

    /// Runs a tool in an open folder. True if it worked, false if it was
    /// stopped; throws what it said otherwise. Its error output is read
    /// while it runs, so a full pipe can't stall it.
    static func run(_ tool: String, _ args: [String], in folder: Int32, input: Int32? = nil, output: Int32? = nil, cancel: CancellationFlag) throws -> Bool {
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { throw SafeFile.error(errno, tool) }
        for e in ends { _ = fcntl(e, F_SETFD, FD_CLOEXEC) }
        let errors = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true)
        posix_spawn_file_actions_addfchdir_np(&actions, folder)
        if let input { posix_spawn_file_actions_adddup2(&actions, input, 0) } else { posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) }
        if let output { posix_spawn_file_actions_adddup2(&actions, output, 1) } else { posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) }
        posix_spawn_file_actions_adddup2(&actions, ends[1], 2)
        // Nothing else that's open here, and no signals held back.
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        // Nothing from this app's own environment: ZIPOPT, PATH and the like
        // could make a tool run another program, which would then have this
        // app's access to files.
        let environment = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=" + NSHomeDirectory(), "TMPDIR=" + NSTemporaryDirectory(), "LANG=en_US.UTF-8"]
        var argv = ([tool] + args).map { strdup($0) } + [nil], env = environment.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) }; env.forEach { free($0) } }
        SafeFile.willOpen(tool)
        var pid: pid_t = 0
        let code = posix_spawn(&pid, tool, &actions, &attributes, &argv, &env)
        close(ends[1])
        guard code == 0 else { throw SafeFile.error(code, tool) }

        let said = OSAllocatedUnfairLock(initialState: Data()), read = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            while let d = try? errors.read(upToCount: 4096), !d.isEmpty {
                said.withLock { if $0.count < 16_384 { $0.append(d) } }
            }
            read.signal()
        }
        var status: Int32 = 0, stopped = false
        while true {
            let r = waitpid(pid, &status, WNOHANG)
            if r == pid { break }
            if r < 0 && errno != EINTR { status = -1; break }
            if cancel.isCancelled && !stopped { stopped = true; kill(pid, SIGTERM) }
            usleep(20_000)
        }
        read.wait()
        if stopped { return false }
        guard status == 0 else { throw Failure.tool(String(decoding: said.withLock { $0 }, as: UTF8.self)) }
        return true
    }
}
