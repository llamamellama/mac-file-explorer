import AppKit
import ExplorerCore

/// Download Now and Remove Download for files in iCloud Drive and in cloud
/// services' folders (OneDrive, Dropbox, Google Drive …).
///
/// Removing a download only frees the space on this Mac; the file stays in
/// the cloud. It's refused for anything with changes that haven't finished
/// uploading, so it can't lose work that exists only here.
///
/// (A file provider's own NSFileProviderManager calls only work for the app
/// that provides the files, so they're of no use here.)
@MainActor
enum CloudFiles {
    /// Asks before a preview downloads files that are only in the cloud.
    static func confirmPreviewDownload(_ urls: [URL], window: NSWindow?) -> Bool {
        let a = NSAlert()
        a.messageText = urls.count == 1
            ? L("Download “%@”?", FileItem.visible(urls[0].lastPathComponent))
            : Lp("Download %@ item?", "Download %@ items?", urls.count, Format.count(urls.count))
        a.informativeText = L("It's only in the cloud. Previewing it downloads it to this Mac.")
        a.addButton(withTitle: L("Download"))
        a.addButton(withTitle: L("Cancel"))
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Downloads files that are only in the cloud, and for a folder every
    /// such file inside it. Returns at once; the work happens in the
    /// background and the files appear as they arrive.
    static func download(_ urls: [URL], model: ExplorerModel) {
        DispatchQueue.global(qos: .utility).async {
            var files: [URL] = []
            for url in urls {
                var st = stat()
                guard lstat(url.path, &st) == 0 else { continue }
                if (st.st_mode & S_IFMT) == S_IFDIR {
                    files += cloudOnlyFiles(in: url)
                } else {
                    files.append(url)
                }
            }
            var failed: [String] = []
            for url in files {
                do {
                    try FileManager.default.startDownloadingUbiquitousItem(at: url)
                } catch {
                    // Some services only download when a file is read: ask
                    // for it through a file coordinator, which waits for it.
                    var error: NSError?
                    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { _ in }
                    if let error { failed.append(L("“%@”: %@", FileItem.visible(url.lastPathComponent), error.localizedDescription)) }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if !failed.isEmpty {
                        FileActions.alert(L("Some items couldn't be downloaded."),
                                          info: failed.prefix(8).joined(separator: "\n"), window: model.window)
                    }
                    model.refresh()
                }
            }
        }
        refreshSoon(model)
    }

    /// The files in a folder (and the folders in it) that are only in the
    /// cloud. Looking fetches the listings of folders that are only in the
    /// cloud too, which downloading them needs anyway.
    nonisolated private static func cloudOnlyFiles(in folder: URL) -> [URL] {
        var out: [URL] = []
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [],
                                                     errorHandler: { _, _ in true }) else { return [] }
        for case let u as URL in e {
            var st = stat()
            guard lstat(u.path, &st) == 0, (st.st_mode & S_IFMT) != S_IFDIR, Dataless.check(st) else { continue }
            out.append(u)
        }
        return out
    }

    /// Removes the local copies, keeping the files in the cloud. For a
    /// folder, each file inside that's on this Mac.
    ///
    /// A file goes only if its cloud service says it's fully uploaded with
    /// no conflicts; macOS itself also refuses to remove a file with changes
    /// it hasn't uploaded. So nothing that exists only on this Mac is lost.
    static func removeDownload(_ urls: [URL], model: ExplorerModel) {
        Task { @MainActor in
            let failed = await Task.detached(priority: .utility) { () -> [String] in
                var failed: [String] = []
                for url in urls {
                    for file in downloadedFiles(at: url) {
                        if let problem = evictNow(file) {
                            failed.append(L("“%@”: %@", FileItem.visible(file.lastPathComponent), problem))
                        }
                    }
                }
                return failed
            }.value
            if !failed.isEmpty {
                var info = failed.prefix(8).joined(separator: "\n")
                if failed.count > 8 { info += "\n…" }
                FileActions.alert(L("Some downloads couldn't be removed."), info: info, window: model.window)
            }
            refreshSoon(model)
        }
    }

    /// Removes one file's download. Returns a description of the problem,
    /// or nil if it worked.
    static func evict(_ url: URL) async -> String? {
        await Task.detached(priority: .utility) { evictNow(url) }.value
    }

    nonisolated private static func evictNow(_ url: URL) -> String? {
        let keys: Set<URLResourceKey> = [.ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
                                         .ubiquitousItemHasUnresolvedConflictsKey]
        let v = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: keys.union([.ubiquitousItemIsExcludedFromSyncKey]))
        // Finder's notes and files iCloud leaves out have no copy there.
        if url.lastPathComponent == ".DS_Store" || v?.ubiquitousItemIsExcludedFromSync == true { return nil }
        guard v?.ubiquitousItemIsUploaded == true, v?.ubiquitousItemIsUploading != true,
              v?.ubiquitousItemHasUnresolvedConflicts != true else {
            return L("It has changes that aren't in the cloud yet.")
        }
        do {
            try FileManager.default.evictUbiquitousItem(at: url)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The item itself if it's a file on this Mac, or for a folder every
    /// file inside it that's on this Mac. Looking downloads nothing.
    nonisolated private static func downloadedFiles(at url: URL) -> [URL] {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return [] }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return Dataless.check(st) ? [] : [url] }
        return Dataless.withoutDownloading {
            var out: [URL] = []
            guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [],
                                                         errorHandler: { _, _ in true }) else { return [] }
            for case let u as URL in e {
                var s = stat()
                guard lstat(u.path, &s) == 0 else { continue }
                if Dataless.check(s) {
                    if (s.st_mode & S_IFMT) == S_IFDIR { e.skipDescendants() }
                    continue
                }
                if (s.st_mode & S_IFMT) == S_IFREG { out.append(u) }
            }
            return out
        }
    }

    private static func refreshSoon(_ model: ExplorerModel) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { model.refresh() }
    }
}
