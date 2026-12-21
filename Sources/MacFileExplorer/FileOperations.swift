import AppKit
import ExplorerCore
import Observation

/// Runs copy and move jobs in the background and reports progress.
@MainActor @Observable
final class FileOperationCenter {
    final class Job: Identifiable {
        let id = UUID()
        let title: String
        var fraction: Double = 0
        var detail = ""
        var cancelled = false
        /// Read from the copying thread without waiting for the main thread.
        let flag = CancellationFlag()
        var totalBytes: UInt64 = 0
        var doneBytes: UInt64 = 0
        var started = Date()
        init(title: String) { self.title = title }
    }

    private(set) var jobs: [Job] = []
    /// Bumped on progress so views refresh.
    private(set) var tick = 0

    enum ConflictChoice { case replace, keepBoth, skip, stop }

    /// How one item got to its new place.
    private enum Placement { case renamed, copied(partial: Bool), stopped }

    /// Copies or moves `urls` into `folder`. Calls `done` with the new URLs.
    ///
    /// Copies (and moves to another drive) go through `FileCopier`, which
    /// reports bytes, skips files it can't read instead of stopping, and
    /// stops promptly. A move to another drive deletes the original only
    /// once every file arrived. A move on the same drive is a rename.
    func transfer(_ urls: [URL], to folder: URL, move: Bool, undo: UndoManager?, done: (([URL]) -> Void)? = nil) {
        let sources = urls.map(\.standardizedFileURL)
        guard !sources.isEmpty else { return }
        let n = sources.count, to = FileItem.displayName(folder)
        let job = Job(title: move
            ? Lp("Moving %@ item to “%@”", "Moving %@ items to “%@”", n, Format.count(n), to)
            : Lp("Copying %@ item to “%@”", "Copying %@ items to “%@”", n, Format.count(n), to))
        jobs.append(job)
        let dest = folder.standardizedFileURL
        let index = AppModel.shared.indexService.index

        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager()
            var results: [(from: URL, to: URL)] = []
            var errors: [String] = []
            var replaced: [(original: URL, trashed: URL)] = []
            var applyToAll: ConflictChoice?
            // Items this job has put in place. Search results can hold several
            // files with the same name; the second must never replace the first.
            var placed = Set<NSObject>()

            // Which items need their data copied, and how much that is.
            func sameDrive(_ a: URL, _ b: URL) -> Bool {
                var x = stat(), y = stat()
                return lstat(a.path, &x) == 0 && stat(b.path, &y) == 0 && x.st_dev == y.st_dev
            }
            let needsCopy = sources.map { !move || !sameDrive($0, dest) }
            Self.progress(job, 0, L("Getting ready…"))
            var total: UInt64 = 0
            for (src, copy) in zip(sources, needsCopy) where copy {
                total &+= FileCopier.totalSize(of: src.path, index: index, cancel: job.flag)
            }
            let copier = FileCopier(cancel: job.flag) { bytes in Self.progressBytes(job, done: bytes, total: total) }
            Self.startBytes(job, total: total)

            func place(_ src: URL, at dst: URL, copy: Bool) throws -> Placement {
                if !copy {
                    try fm.moveItem(at: src, to: dst)
                    return .renamed
                }
                switch try copier.copy(src.path, to: dst.path) {
                case .complete: return .copied(partial: false)
                case .partial: return .copied(partial: true)
                case .stopped: return .stopped
                }
            }
            func undoPlacement(_ p: Placement, src: URL, at dst: URL) {
                if case .renamed = p { try? fm.moveItem(at: dst, to: src) } else { try? fm.removeItem(at: dst) }
            }

            outer: for (k, src) in sources.enumerated() {
                if job.flag.isCancelled { break }
                let shown = FileItem.visible(src.lastPathComponent)
                if total == 0 { Self.progress(job, Double(k) / Double(sources.count), shown) }
                var target = dest.appendingPathComponent(src.lastPathComponent)
                var replacing: URL?

                // Compare by identity, so another spelling of the same folder
                // (letter case, a symlinked folder) can't fool the checks.
                if FileIdentity.same(src.deletingLastPathComponent(), dest) {
                    if move { continue }  // already here
                    target = FileActions.uniqueURL(for: target, copySuffix: true)
                } else if FileIdentity.isInside(dest, src, followInner: true) {
                    errors.append(L("“%@” can't be put inside itself.", shown))
                    continue
                } else if FileIdentity.exists(target) {
                    if FileIdentity.isInside(src, target, followInner: false) {
                        errors.append(L("“%@” is inside the “%@” it would replace, so it was left where it is.", shown, FileItem.visible(target.lastPathComponent)))
                        continue
                    }
                    var choice = applyToAll
                    if let id = FileIdentity.id(target), placed.contains(id) {
                        choice = .keepBoth
                    } else if choice == nil {
                        let (c, all) = DispatchQueue.main.sync {
                            MainActor.assumeIsolated { FileOperationCenter.askConflict(source: src, existing: target, folder: dest) }
                        }
                        choice = c
                        if all { applyToAll = c }
                    }
                    switch choice! {
                    case .stop: break outer
                    case .skip: continue
                    case .keepBoth: target = FileActions.uniqueURL(for: target, copySuffix: false)
                    case .replace: replacing = target
                    }
                }
                do {
                    let placement: Placement
                    let final: URL
                    if let old = replacing {
                        // Put the new item next to the old one under a hidden name
                        // first. The old one goes to the Trash only once that worked.
                        let temp = dest.appendingPathComponent(".mfe-\(UUID().uuidString)-\(src.lastPathComponent)")
                        placement = try place(src, at: temp, copy: needsCopy[k])
                        if case .stopped = placement { break outer }
                        var trashed: NSURL?
                        do {
                            try fm.trashItem(at: old, resultingItemURL: &trashed)
                        } catch {
                            undoPlacement(placement, src: src, at: temp)
                            throw error
                        }
                        do {
                            try fm.moveItem(at: temp, to: old)
                        } catch {
                            if let t = trashed as URL? { try? fm.moveItem(at: t, to: old) }
                            undoPlacement(placement, src: src, at: temp)
                            throw error
                        }
                        if let t = trashed as URL? { replaced.append((original: old, trashed: t)) }
                        final = old
                    } else {
                        placement = try place(src, at: target, copy: needsCopy[k])
                        if case .stopped = placement { break outer }
                        final = target
                    }
                    if let id = FileIdentity.id(final) { placed.insert(id) }
                    if move, case let .copied(partial) = placement {
                        // A move to another drive: remove the original only if
                        // every file arrived.
                        if partial {
                            errors.append(L("“%@”: some files inside couldn't be moved, so the original was kept.", shown))
                            continue
                        }
                        do {
                            try fm.removeItem(at: src)
                        } catch {
                            errors.append(L("“%@” was copied, but the original couldn't be removed: %@", shown, FileActions.explain(error)))
                            continue
                        }
                    }
                    if !move, case .copied(true) = placement {
                        errors.append(L("“%@”: some files inside couldn't be copied.", shown))
                    }
                    results.append((src, final))
                } catch {
                    errors.append(L("“%@”: %@", shown, FileActions.explain(error)))
                }
            }
            let skipped = copier.skipped.map { L("%@: %@", FileItem.visible(($0.path as NSString).abbreviatingWithTildeInPath), $0.reason) }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let center = AppModel.shared.operations
                    center.jobs.removeAll { $0 === job }
                    if !results.isEmpty {
                        if move {
                            FileActions.registerMoveUndo(results, restoring: replaced, undo: undo)
                            AppModel.shared.clearCut()
                        } else {
                            FileActions.registerCopyUndo(results.map(\.to), restoring: replaced, undo: undo)
                        }
                    }
                    let problems = errors + skipped
                    if !problems.isEmpty {
                        FileOperationCenter.reportProblems(problems, move: move)
                    }
                    done?(results.map(\.to))
                }
            }
        }
    }

    func cancel(_ job: Job) {
        job.cancelled = true
        job.flag.cancel()
    }

    nonisolated static func isCancelled(_ job: Job) -> Bool { job.flag.isCancelled }

    nonisolated private static func progress(_ job: Job, _ fraction: Double, _ detail: String) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                job.fraction = fraction
                job.detail = detail
                AppModel.shared.operations.tick += 1
            }
        }
    }

    nonisolated private static func startBytes(_ job: Job, total: UInt64) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                job.totalBytes = total
                job.started = Date()
                job.detail = total > 0 ? L("%@ of %@", Format.size(0), Format.size(Int64(clamping: total))) : ""
                AppModel.shared.operations.tick += 1
            }
        }
    }

    /// "1.2 GB of 4.5 GB · 85 MB/s · about 40 s left"
    nonisolated private static func progressBytes(_ job: Job, done: UInt64, total: UInt64) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                job.doneBytes = done
                guard total > 0 else { return }
                job.fraction = min(1, Double(done) / Double(total))
                var parts = [L("%@ of %@", Format.size(Int64(clamping: done)), Format.size(Int64(clamping: total)))]
                let elapsed = Date().timeIntervalSince(job.started)
                if elapsed > 1, done > 0 {
                    let speed = Double(done) / elapsed
                    parts.append(L("%@/s", Format.size(Int64(speed))))
                    let left = Double(total &- min(done, total)) / speed
                    if left >= 1, let t = remainingFormatter.string(from: left) { parts.append(L("about %@ left", t)) }
                }
                job.detail = parts.joined(separator: " · ")
                AppModel.shared.operations.tick += 1
                #if DEBUG
                if logToConsole { print("progress:", job.detail) }
                #endif
            }
        }
    }

    private static let remainingFormatter: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        var cal = Calendar.current
        cal.locale = Loc.locale
        f.calendar = cal
        f.allowedUnits = [.hour, .minute, .second]
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        return f
    }()

    #if DEBUG
    /// Debug checks from a script: print progress and problems instead of
    /// showing them.
    static var logToConsole = false
    #endif

    /// Lists what went wrong. Long lists can be copied in full.
    static func reportProblems(_ problems: [String], move: Bool) {
        #if DEBUG
        if logToConsole {
            for p in problems { print("problem:", p) }
            return
        }
        #endif
        let alert = NSAlert()
        alert.messageText = move ? L("Some items couldn't be moved.") : L("Some items couldn't be copied.")
        var info = problems.prefix(8).joined(separator: "\n")
        if problems.count > 8 { info += "\n" + L("…and %@ more.", Format.count(problems.count - 8)) }
        alert.informativeText = info
        alert.addButton(withTitle: L("OK"))
        alert.addButton(withTitle: L("Copy List"))
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(problems.joined(separator: "\n"), forType: .string)
        }
    }

    /// The Windows "Replace or Skip Files" dialog. Keep Both is the default,
    /// so pressing Return never sends anything to the Trash.
    static func askConflict(source: URL, existing: URL, folder: URL) -> (ConflictChoice, Bool) {
        func describe(_ url: URL) -> String {
            let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey])
            let date = Format.date(v?.contentModificationDate)
            return v?.isDirectory == true ? L("folder, modified %@", date)
                : L("%@, modified %@", Format.size(Int64(v?.fileSize ?? 0)), date)
        }
        let alert = NSAlert()
        alert.messageText = L("“%@” already exists in “%@”.", FileItem.visible(existing.lastPathComponent),
                              FileItem.visible(FileItem.displayName(folder)))
        alert.informativeText = L("Already there: %@\nNew one: %@\n\nReplace moves the one already there to the Trash.",
                                  describe(existing), describe(source))
        alert.addButton(withTitle: L("Keep Both"))
        let replace = alert.addButton(withTitle: L("Replace"))
        replace.hasDestructiveAction = true
        alert.addButton(withTitle: L("Skip"))
        alert.addButton(withTitle: L("Stop"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L("Do this for all remaining conflicts")
        let r = alert.runModal()
        let all = alert.suppressionButton?.state == .on
        switch r {
        case .alertFirstButtonReturn: return (.keepBoth, all)
        case .alertSecondButtonReturn: return (.replace, all)
        case .alertThirdButtonReturn: return (.skip, all)
        default: return (.stop, false)
        }
    }
}

/// File actions shared by menus, the command bar and keyboard shortcuts.
@MainActor
enum FileActions {
    static let fm = FileManager.default

    // MARK: Names

    /// "Name (2).txt" or, for copies into the same folder, "Name - Copy.txt".
    nonisolated static func uniqueURL(for url: URL, copySuffix: Bool) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) && !copySuffix { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : (url.lastPathComponent as NSString).deletingPathExtension
        func make(_ name: String) -> URL { dir.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)") }
        if copySuffix {
            var candidate = make(L("%@ - Copy", base))
            var n = 2
            while fm.fileExists(atPath: candidate.path) {
                candidate = make(L("%@ - Copy (%@)", base, "\(n)"))
                n += 1
            }
            return candidate
        }
        var n = 2
        var candidate = make("\(base) (\(n))")
        while fm.fileExists(atPath: candidate.path) {
            n += 1
            candidate = make("\(base) (\(n))")
        }
        return candidate
    }

    nonisolated static func explain(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError) {
            return L("You don't have permission.")
        }
        return ns.localizedDescription
    }

    static func alert(_ message: String, info: String? = nil, window: NSWindow? = nil) {
        let a = NSAlert()
        a.messageText = message
        if let info { a.informativeText = info }
        if let w = window ?? NSApp.keyWindow { a.beginSheetModal(for: w) } else { a.runModal() }
    }

    // MARK: New

    static func newFolder(in model: ExplorerModel) {
        guard let dir = model.targetFolder else { return }
        let url = uniqueURL(for: dir.appendingPathComponent(L("New folder|file name")), copySuffix: false)
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            registerCreateUndo(url, name: L("New Folder|undo"), undo: model.undoManager)
            model.reload(select: [url], rename: url)
        } catch {
            alert(L("Couldn't create a folder here."), info: explain(error))
        }
    }

    static func newTextDocument(in model: ExplorerModel) {
        guard let dir = model.targetFolder else { return }
        let url = uniqueURL(for: dir.appendingPathComponent(L("New Text Document|file name") + ".txt"), copySuffix: false)
        guard fm.createFile(atPath: url.path, contents: Data()) else {
            alert(L("Couldn't create a file here."))
            return
        }
        registerCreateUndo(url, name: L("New Text Document|undo"), undo: model.undoManager)
        model.reload(select: [url], rename: url)
    }

    // MARK: Rename

    enum RenameResult {
        case renamed(URL)
        case unchanged
        /// The name can't be used; edit it again, keeping what was typed.
        case editAgain
    }

    /// Renames in place. `thenRename` starts renaming that item once the
    /// folder reloads (Tab moves to the next name).
    @discardableResult
    static func rename(_ url: URL, to rawName: String, model: ExplorerModel, thenRename: URL? = nil) -> RenameResult {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != url.lastPathComponent else { return .unchanged }
        guard !name.contains("/"), name != ".", name != ".." else {
            alert(L("A file name can't contain “/”."))
            return .editAgain
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        let oldExt = url.pathExtension, newExt = target.pathExtension
        var isDir: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isDir)
        if !isDir.boolValue, !oldExt.isEmpty, oldExt.lowercased() != newExt.lowercased() {
            let a = NSAlert()
            a.messageText = newExt.isEmpty ? L("Remove the extension “.%@”?", oldExt)
                : L("Change the extension from “.%@” to “.%@”?", oldExt, newExt)
            a.informativeText = L("If you change a file name extension, the file might open in a different app or become unusable.")
            a.addButton(withTitle: L("Change"))
            a.addButton(withTitle: L("Cancel"))
            if a.runModal() != .alertFirstButtonReturn { return .editAgain }
        }
        if fm.fileExists(atPath: target.path) && target.path.lowercased() != url.path.lowercased() {
            alert(L("There is already an item named “%@” in this folder.", FileItem.visible(name)),
                  info: L("Choose a different name."))
            return .editAgain
        }
        do {
            try fm.moveItem(at: url, to: target)
            registerRenameUndo(from: url, to: target, undo: model.undoManager)
            if !model.isSearching { model.reload(select: [target], rename: thenRename) }
            return .renamed(target)
        } catch {
            alert(L("Couldn't rename “%@”.", FileItem.visible(url.lastPathComponent)), info: explain(error))
            return .editAgain
        }
    }

    // MARK: Duplicate

    /// ⌘D: a copy of each item next to it, named "Name - Copy".
    static func duplicate(_ urls: [URL], model: ExplorerModel) {
        let byFolder = Dictionary(grouping: urls, by: { $0.deletingLastPathComponent().standardizedFileURL })
        for (folder, items) in byFolder {
            AppModel.shared.operations.transfer(items, to: folder, move: false, undo: model.undoManager) { copies in
                if !model.isSearching, !copies.isEmpty { model.reload(select: copies) }
            }
        }
    }

    // MARK: Delete

    static func trash(_ urls: [URL], model: ExplorerModel) {
        guard !urls.isEmpty else { return }
        // Search results can come from anywhere on the Mac, so ask first.
        if urls.count >= 20 || (model.isSearching && urls.count > 1) {
            let a = NSAlert()
            a.messageText = Lp("Move %@ item to the Trash?", "Move %@ items to the Trash?", urls.count, Format.count(urls.count))
            a.informativeText = model.isSearching
                ? L("These are search results, so they may be in many different folders.")
                : L("You can undo this, or take them back out of the Trash.")
            a.addButton(withTitle: L("Move to Trash"))
            a.addButton(withTitle: L("Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        var moved: [(URL, URL)] = []
        var failed: [String] = []
        for url in urls {
            var out: NSURL?
            do {
                try fm.trashItem(at: url, resultingItemURL: &out)
                if let o = out as URL? { moved.append((url, o)) }
            } catch {
                failed.append(L("“%@”: %@", FileItem.visible(url.lastPathComponent), explain(error)))
            }
        }
        if !moved.isEmpty {
            let undo = model.undoManager
            undo?.registerUndo(withTarget: AppModel.shared) { _ in
                MainActor.assumeIsolated {
                    for (original, trashed) in moved {
                        try? FileManager.default.moveItem(at: trashed, to: original)
                    }
                    model.refresh()
                }
            }
            undo?.setActionName(L("Move to Trash|undo"))
        }
        if !failed.isEmpty { alert(L("Some items couldn't be moved to the Trash."), info: failed.joined(separator: "\n")) }
        model.refresh()
    }

    /// Shift+Delete: delete without the Trash, after asking.
    static func deletePermanently(_ urls: [URL], model: ExplorerModel) {
        guard !urls.isEmpty else { return }
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = urls.count == 1
            ? L("Permanently delete “%@”?", FileItem.visible(urls[0].lastPathComponent))
            : L("Permanently delete these %@ items?", Format.count(urls.count))
        a.informativeText = L("This can't be undone. The items won't go to the Trash.")
        let delete = a.addButton(withTitle: L("Delete"))
        delete.hasDestructiveAction = true
        let cancel = a.addButton(withTitle: L("Cancel"))
        // Return means Cancel here; deleting takes a click.
        delete.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        guard a.runModal() == .alertFirstButtonReturn else { return }
        var failed: [String] = []
        for url in urls {
            do { try fm.removeItem(at: url) } catch { failed.append(L("“%@”: %@", FileItem.visible(url.lastPathComponent), explain(error))) }
        }
        if !failed.isEmpty { alert(L("Some items couldn't be deleted."), info: failed.joined(separator: "\n")) }
        model.refresh()
    }

    // MARK: Clipboard

    static func copy(_ model: ExplorerModel) {
        let urls = model.selectedURLs
        guard !urls.isEmpty else { return }
        AppModel.shared.copyToPasteboard(urls, cut: false)
        model.list?.refreshVisible()
    }

    static func cut(_ model: ExplorerModel) {
        let urls = model.selectedURLs
        guard !urls.isEmpty else { return }
        AppModel.shared.copyToPasteboard(urls, cut: true)
        model.list?.refreshVisible()
    }

    static func paste(into folder: URL? = nil, model: ExplorerModel) {
        guard let dest = folder ?? model.targetFolder else { return }
        let (urls, isCut) = AppModel.shared.pasteboardFiles()
        guard !urls.isEmpty else { return }
        AppModel.shared.operations.transfer(urls, to: dest, move: isCut, undo: model.undoManager) { [weak model] created in
            model?.reload(select: created)
        }
    }

    static func copyPaths(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(urls.map { shellQuoted($0.path) }.joined(separator: "\n"), forType: .string)
    }

    /// A path as a shell reads it: unchanged when it's plain, otherwise in
    /// single quotes, so pasting it into Terminal can't run anything.
    nonisolated static func shellQuoted(_ path: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+@%=,:")
        if !path.isEmpty, path.unicodeScalars.allSatisfy({ plain.contains($0) }) { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Undo

    static func registerRenameUndo(from: URL, to: URL, undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            MainActor.assumeIsolated {
                try? FileManager.default.moveItem(at: to, to: from)
                registerRenameUndo(from: to, to: from, undo: undo)
            }
        }
        undo?.setActionName(L("Rename|undo"))
    }

    /// `restoring` lists items that Replace sent to the Trash; undo puts
    /// them back once the new items are out of the way.
    static func registerMoveUndo(_ pairs: [(from: URL, to: URL)], restoring: [(original: URL, trashed: URL)] = [],
                                 undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            MainActor.assumeIsolated {
                for p in pairs { try? FileManager.default.moveItem(at: p.to, to: p.from) }
                for r in restoring { try? FileManager.default.moveItem(at: r.trashed, to: r.original) }
                if restoring.isEmpty { registerMoveUndo(pairs.map { (from: $0.to, to: $0.from) }, undo: undo) }
            }
        }
        undo?.setActionName(L("Move|undo"))
    }

    static func registerCopyUndo(_ created: [URL], restoring: [(original: URL, trashed: URL)] = [], undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            for u in created { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) }
            for r in restoring { try? FileManager.default.moveItem(at: r.trashed, to: r.original) }
        }
        undo?.setActionName(L("Copy|undo"))
    }

    static func registerCreateUndo(_ url: URL, name: String, undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        undo?.setActionName(name)
    }

    // MARK: Archives

    /// Compress to ZIP, with /usr/bin/ditto or /usr/bin/zip run directly (no
    /// shell). Items from several folders, as search results can be, are
    /// gathered first, so the archive holds exactly what was selected.
    static func compress(_ urls: [URL], model: ExplorerModel) {
        let items = urls.map(\.standardizedFileURL)
        guard let first = items.first else { return }
        let gone = items.filter { !FileIdentity.exists($0) }
        guard gone.isEmpty else {
            alert(L("Some items no longer exist."), info: gone.prefix(8).map { FileItem.visible($0.lastPathComponent) }.joined(separator: "\n"))
            return
        }
        let dir = first.deletingLastPathComponent()
        let oneFolder = Set(items.map { $0.deletingLastPathComponent().path }).count == 1
        let name = items.count == 1 ? "\(first.lastPathComponent).zip" : L("Archive|file name") + ".zip"
        let dest = uniqueURL(for: dir.appendingPathComponent(name), copySuffix: false)
        let removePartial: @Sendable () -> Void = { try? FileManager.default.removeItem(at: dest) }
        let finish: @MainActor (Bool, String) -> Void = { ok, output in
            if ok { model.reload(select: [dest]) } else if !output.isEmpty { alert(L("Couldn't compress."), info: output) }
        }

        if items.count == 1 {
            // A folder keeps its name inside the archive. A single file is stored
            // on its own, without the name of the folder it was in.
            let keepParent = FileItem.isDirectory(first) ? ["--keepParent"] : []
            run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc"] + keepParent + [first.path, dest.path],
                in: dir, title: L("Compressing…"), onFailure: removePartial, done: finish)
        } else if oneFolder {
            // "./" keeps a file name that starts with "-" from being read as an option.
            run("/usr/bin/zip", ["-r", "-y", "-q", dest.path] + items.map { "./" + $0.lastPathComponent },
                in: dir, title: L("Compressing…"), onFailure: removePartial, done: finish)
        } else {
            // Copies in a temporary folder on the same disk (clones on APFS, so
            // they take no extra space), then archive that folder's contents.
            guard let stage = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                           appropriateFor: dest, create: true) else {
                alert(L("Couldn't prepare the archive."))
                return
            }
            let gather: @Sendable () throws -> Void = {
                for u in items {
                    let t = FileActions.uniqueURL(for: stage.appendingPathComponent(u.lastPathComponent), copySuffix: false)
                    try FileManager.default.copyItem(at: u, to: t)
                }
            }
            run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", stage.path, dest.path], in: stage,
                title: L("Compressing…"), prepare: gather, onFailure: removePartial,
                cleanup: { try? FileManager.default.removeItem(at: stage) }, done: finish)
        }
    }

    /// Extract All, into a new folder next to the archive. ditto and tar keep
    /// every entry inside that folder.
    static func extract(_ url: URL, model: ExplorerModel) {
        let dir = url.deletingLastPathComponent()
        var base = url.lastPathComponent
        for suffix in [".tar.gz", ".tar.bz2", ".tar.xz", ".tgz", ".zip", ".tar"] where base.lowercased().hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            break
        }
        let dest = uniqueURL(for: dir.appendingPathComponent(base), copySuffix: false)
        do { try fm.createDirectory(at: dest, withIntermediateDirectories: false) } catch {
            alert(L("Couldn't create “%@”.", FileItem.visible(dest.lastPathComponent)), info: explain(error))
            return
        }
        let isZip = url.pathExtension.lowercased() == "zip"
        let tool = isZip ? "/usr/bin/ditto" : "/usr/bin/tar"
        let args = isZip ? ["-x", "-k", url.path, dest.path] : ["-x", "-f", url.path, "-C", dest.path]
        run(tool, args, in: dir, title: L("Extracting…"), onFailure: { try? FileManager.default.removeItem(at: dest) }) { ok, output in
            if ok { model.navigate(to: dest) } else if !output.isEmpty {
                alert(L("Couldn't extract “%@”.", FileItem.visible(url.lastPathComponent)), info: output)
            }
        }
    }

    static func isArchive(_ url: URL) -> Bool {
        let n = url.lastPathComponent.lowercased()
        return [".zip", ".tar", ".tgz", ".tar.gz", ".tar.bz2", ".tar.xz"].contains { n.hasSuffix($0) }
    }

    /// Runs a tool in the background with a progress strip. Its error output
    /// is read while it runs (so a full pipe can't stall it), and Stop ends it.
    /// `onFailure` runs if it fails or is stopped; `cleanup` always runs.
    /// When stopped, `done` gets an empty message and shows no alert.
    private static func run(_ tool: String, _ args: [String], in dir: URL, title: String,
                            prepare: (@Sendable () throws -> Void)? = nil,
                            onFailure: (@Sendable () -> Void)? = nil,
                            cleanup: (@Sendable () -> Void)? = nil,
                            done: @escaping @MainActor (Bool, String) -> Void) {
        let center = AppModel.shared.operations
        let job = FileOperationCenter.Job(title: title)
        center.addJob(job)
        DispatchQueue.global(qos: .userInitiated).async {
            var ok = false
            var stopped = false
            var message = ""
            let errors = OutputCollector()
            do {
                try prepare?()
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = args
                p.currentDirectoryURL = dir
                p.standardInput = FileHandle.nullDevice
                p.standardOutput = FileHandle.nullDevice
                let pipe = Pipe()
                p.standardError = pipe
                pipe.fileHandleForReading.readabilityHandler = { h in
                    let d = h.availableData
                    if d.isEmpty { h.readabilityHandler = nil } else { errors.add(d) }
                }
                try p.run()
                while p.isRunning {
                    if FileOperationCenter.isCancelled(job) {
                        p.terminate()
                        stopped = true
                        break
                    }
                    usleep(100_000)
                }
                p.waitUntilExit()
                pipe.fileHandleForReading.readabilityHandler = nil
                ok = !stopped && p.terminationStatus == 0
                message = stopped ? "" : errors.text
            } catch {
                message = FileActions.explain(error)
            }
            if !ok { onFailure?() }
            cleanup?()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    center.removeJob(job)
                    done(ok, message)
                }
            }
        }
    }

    // MARK: Other

    /// "Create shortcut": a Finder alias next to the item.
    static func makeAlias(_ urls: [URL], model: ExplorerModel) {
        var made: [URL] = []
        for url in urls {
            let alias = uniqueURL(for: url.deletingLastPathComponent().appendingPathComponent(L("%@ alias", url.lastPathComponent)),
                                  copySuffix: false)
            do {
                let data = try url.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
                try URL.writeBookmarkData(data, to: alias)
                made.append(alias)
            } catch {
                alert(L("Couldn't make an alias of “%@”.", FileItem.visible(url.lastPathComponent)), info: explain(error))
            }
        }
        if !made.isEmpty { model.reload(select: made) }
    }

    static func openInTerminal(_ folder: URL) {
        // Terminal runs a file it's given, so only ever hand it a folder.
        guard FileItem.isDirectory(folder) else { return }
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    static func revealInFinder(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func chooseAppAndOpen(_ urls: [URL]) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = L("Open")
        panel.message = L("Choose an app to open the selected items")
        if panel.runModal() == .OK, let app = panel.url { open(urls, with: app) }
    }

    static func connectToServer() {
        let a = NSAlert()
        a.messageText = L("Connect to Server")
        a.informativeText = L("Enter a server address, for example smb://server/share or afp://server.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "smb://"  // not localized
        a.accessoryView = field
        a.addButton(withTitle: L("Connect"))
        a.addButton(withTitle: L("Cancel"))
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["smb", "afp", "nfs", "vnc", "cifs"].contains(scheme) else {
            alert(L("That isn't a server address."), info: L("Use a form like smb://server/share."))
            return
        }
        NSWorkspace.shared.open(url)
    }
}

/// Collects a tool's error output from another thread, keeping the first 16 KB.
final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func add(_ d: Data) {
        lock.withLock { if data.count < 16_384 { data.append(d.prefix(16_384 - data.count)) } }
    }

    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

extension FileOperationCenter {
    func addJob(_ job: Job) { jobs.append(job) }
    func removeJob(_ job: Job) { jobs.removeAll { $0 === job } }
}
