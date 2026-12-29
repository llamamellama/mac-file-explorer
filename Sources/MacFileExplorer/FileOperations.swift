import AppKit
import ExplorerCore
import Observation
import os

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

    /// Stops every job. Each removes its unfinished copy as it ends.
    func cancelAll() { for j in jobs { cancel(j) } }
    /// Bumped on progress so views refresh.
    private(set) var tick = 0

    enum ConflictChoice { case replace, keepBoth, skip, stop }

    /// How one item got to its new place.
    private enum Placement { case renamed(URL), copied(URL, partial: Bool), stopped }

    /// One item put in a new place, and which item it was, so Undo can tell
    /// whether it's still there.
    struct Placed: Sendable {
        let from: URL
        let to: URL
        let id: SafeFile.Identity?
    }

    /// An item Replace sent to the Trash.
    struct Replaced: Sendable {
        let original: URL
        let trashed: URL
        let id: SafeFile.Identity?
    }

    /// Copies or moves `urls` into `folder`. Calls `done` with the new URLs.
    ///
    /// Copies (and moves to another drive) go through `FileCopier`, which
    /// makes them in a private folder and then moves them into place,
    /// reports bytes, skips files it can't read instead of stopping, and
    /// stops promptly. A move to another drive deletes the original only
    /// once every file arrived and nothing in it changed meanwhile. A move on
    /// the same drive is a rename. Nothing is ever overwritten. `names` gives
    /// items another name there, by their path.
    func transfer(_ urls: [URL], to folder: URL, move: Bool, undo: UndoManager?, names: [String: String] = [:], done: (([URL]) -> Void)? = nil) {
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
            var results: [Placed] = []
            var errors: [String] = []
            var replaced: [Replaced] = []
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
            // Copying a file that's only in the cloud downloads it: ask first.
            let cloud = zip(sources, needsCopy).reduce(0) { n, pair in
                pair.1 ? n + FileCopier.cloudOnlyCount(of: pair.0.path, cancel: job.flag) : n
            }
            if cloud > 0, !job.flag.isCancelled {
                let go = DispatchQueue.main.sync {
                    MainActor.assumeIsolated { FileOperationCenter.confirmCloudDownload(cloud, move: move) }
                }
                if !go { job.flag.cancel() }
            }
            var total: UInt64 = 0
            for (src, copy) in zip(sources, needsCopy) where copy {
                total &+= FileCopier.totalSize(of: src.path, index: index, cancel: job.flag)
            }
            let copier = FileCopier(cancel: job.flag) { bytes in Self.progressBytes(job, done: bytes, total: total) }
            Self.startBytes(job, total: total)

            /// Puts an item at `target`, or, if that name is taken by the
            /// time it's ready, next to it under a free one. When
            /// replacing, the old item goes to the Trash only once the new
            /// one is ready, and comes back if the new one can't take its
            /// place.
            func place(_ src: URL, at target: URL, copySuffix: Bool, replacing: SafeFile.Identity?, copy: Bool) throws -> Placement {
                func settle(_ ready: String, partial: Bool = false) throws -> URL {
                    func put(_ suffix: Bool) throws -> URL {
                        let name = { (n: Int) in n == 0 ? target.path : FileActions.uniqueURL(for: target, copySuffix: suffix).path }
                        return URL(fileURLWithPath: copy ? try SafeFile.placeCopy(ready, name: name) : try SafeFile.place(ready, name: name))
                    }
                    // Never give up a whole item for a copy with files missing.
                    guard let replacing, !partial else { return try put(copySuffix) }
                    guard let trashed = try SafeFile.trash(target, expected: replacing) else { throw CocoaError(.fileWriteUnknown) }
                    let final: URL
                    do { final = try put(false) } catch {
                        if (try? SafeFile.move(trashed.path, to: target.path)) == nil {
                            errors.append(L("“%@”: %@", FileItem.visible(target.lastPathComponent), L("The item it would have replaced is in the Trash.")))
                        }
                        throw error
                    }
                    replaced.append(Replaced(original: target, trashed: trashed, id: SafeFile.identity(trashed.path)))
                    return final
                }
                if !copy { return .renamed(try settle(src.path)) }
                var final = target
                switch try copier.copy(src.path, into: dest.path, place: { final = try settle($0, partial: $1) }) {
                case .complete: return .copied(final, partial: false)
                case .partial: return .copied(final, partial: true)
                case .stopped: return .stopped
                }
            }

            outer: for (k, src) in sources.enumerated() {
                if job.flag.isCancelled { break }
                let shown = FileItem.visible(src.lastPathComponent)
                if total == 0 { Self.progress(job, Double(k) / Double(sources.count), shown) }
                var target = dest.appendingPathComponent(names[src.path] ?? src.lastPathComponent)
                var replacing: SafeFile.Identity?
                let sameFolder = FileIdentity.same(src.deletingLastPathComponent(), dest)
                if move && !sameFolder {
                    do { try SafeFile.checkMayRemove(src.path) } catch {
                        errors.append(L("“%@”: %@", shown, FileActions.explain(error)))
                        continue
                    }
                }

                // Compare by identity, so another spelling of the same folder
                // (letter case, a symlinked folder) can't fool the checks.
                if sameFolder {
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
                    case .replace: replacing = SafeFile.identity(target.path)
                    }
                }
                do {
                    // What the original looks like before it's copied, to
                    // check it against before it's removed.
                    var manifest: SafeFile.Manifest?
                    var unchecked: Error?
                    if move && needsCopy[k] {
                        do { manifest = try SafeFile.Manifest(src.path, cancel: job.flag) } catch { unchecked = error }
                        if job.flag.isCancelled { break outer }
                    }
                    let final: URL
                    var partial = false
                    switch try place(src, at: target, copySuffix: sameFolder, replacing: replacing, copy: needsCopy[k]) {
                    case .stopped: break outer
                    case let .renamed(u): final = u
                    case let .copied(u, p): (final, partial) = (u, p)
                    }
                    if let id = FileIdentity.id(final) { placed.insert(id) }
                    results.append(Placed(from: src, to: final, id: SafeFile.identity(final.path)))
                    if move && needsCopy[k] {
                        // A move to another drive: remove the original only
                        // if all of it arrived and none of it changed.
                        if partial {
                            results.removeLast()
                            errors.append(L("“%@”: some files inside couldn't be moved, so the original was kept.", shown))
                            continue
                        }
                        do {
                            guard let manifest else { throw unchecked ?? CocoaError(.fileReadUnknown) }
                            try SafeFile.removeOriginal(manifest, copiedTo: final.path)
                        } catch let kept as SafeFile.KeptOriginal {
                            results.removeLast()
                            switch kept {
                            case let .changed(path), let .notCopied(path):
                                errors.append(L("“%@” was copied, but “%@” in the original changed meanwhile, so what's left of the original was kept.",
                                                shown, FileItem.visible((path as NSString).lastPathComponent)))
                            case let .couldNotRemove(_, code):
                                errors.append(L("“%@” was copied, but the original couldn't be removed: %@", shown, String(cString: strerror(code))))
                            }
                        } catch {
                            results.removeLast()
                            errors.append(L("“%@” was copied, but the original couldn't be removed: %@", shown, FileActions.explain(error)))
                        }
                    } else if partial {
                        errors.append(L("“%@”: some files inside couldn't be copied.", shown))
                    }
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
                            FileActions.registerCopyUndo(results, restoring: replaced, undo: undo)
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

    /// Asks before a copy downloads items that are only in the cloud.
    static func confirmCloudDownload(_ count: Int, move: Bool) -> Bool {
        #if DEBUG
        if let answer = ProcessInfo.processInfo.environment["MFE_TEST_CLOUD_ANSWER"] {
            print("cloud: asked before copying \(count) item(s); answering \(answer)")
            return answer == "yes"
        }
        #endif
        let alert = NSAlert()
        alert.messageText = move
            ? Lp("Moving downloads %@ item from the cloud.", "Moving downloads %@ items from the cloud.", count, Format.count(count))
            : Lp("Copying downloads %@ item from the cloud.", "Copying downloads %@ items from the cloud.", count, Format.count(count))
        alert.informativeText = L("They're only in the cloud now, so they're downloaded to this Mac first.")
        alert.addButton(withTitle: move ? L("Move") : L("Copy"))
        alert.addButton(withTitle: L("Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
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
    /// Only a suggestion: the name can be taken by the time it's used, so
    /// whatever uses it must fail, not replace, if it is.
    nonisolated static func uniqueURL(for url: URL, copySuffix: Bool) -> URL {
        if !SafeFile.exists(url.path) && !copySuffix { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : (url.lastPathComponent as NSString).deletingPathExtension
        func make(_ name: String) -> URL { dir.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)") }
        if copySuffix {
            var candidate = make(L("%@ - Copy", base))
            var n = 2
            while SafeFile.exists(candidate.path) {
                candidate = make(L("%@ - Copy (%@)", base, "\(n)"))
                n += 1
            }
            return candidate
        }
        var n = 2
        var candidate = make("\(base) (\(n))")
        while SafeFile.exists(candidate.path) {
            n += 1
            candidate = make("\(base) (\(n))")
        }
        return candidate
    }

    nonisolated static func explain(_ error: Error) -> String {
        if let refused = error as? SafeFile.Refusal {
            switch refused {
            case .essential: return L("Your Mac or your account needs this folder, so it can't be moved or deleted here.")
            case .holdsDrive: return L("Another drive is inside this folder. Eject it first.")
            case .changed: return L("It isn't the same item any more, so it was left alone.")
            }
        }
        if SafeFile.isNameTaken(error) { return L("Something else has that name now, so nothing was replaced.") }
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
        do { try SafeFile.createEmptyFile(url.path) } catch {
            alert(L("Couldn't create a file here."), info: explain(error))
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
        do {
            try SafeFile.move(url.path, to: target.path)
            registerRenameUndo(from: url, to: target, undo: model.undoManager)
            if !model.isSearching { model.reload(select: [target], rename: thenRename) }
            return .renamed(target)
        } catch let e where SafeFile.isNameTaken(e) {
            alert(L("There is already an item named “%@” in this folder.", FileItem.visible(name)),
                  info: L("Choose a different name."))
            return .editAgain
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

    /// Set while the finder runs a command: Return there is one key away from
    /// a command picked by mistake, so trashing always asks.
    static var askBeforeTrash = false

    static func trash(_ urls: [URL], model: ExplorerModel) {
        guard !urls.isEmpty else { return }
        let chosen = urls.map { ($0, SafeFile.identity($0.path)) }
        // Search results can come from anywhere on the Mac, so ask first.
        if urls.count >= 20 || (model.isSearching && urls.count > 1) || askBeforeTrash {
            let a = NSAlert()
            a.messageText = Lp("Move %@ item to the Trash?", "Move %@ items to the Trash?", urls.count, Format.count(urls.count))
            a.informativeText = listed(urls.map { FileItem.visible($0.lastPathComponent) }) + "\n\n" + (model.isSearching
                ? L("These are search results, so they may be in many different folders.")
                : L("You can undo this, or take them back out of the Trash."))
            a.addButton(withTitle: L("Move to Trash"))
            a.addButton(withTitle: L("Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        var moved: [FileOperationCenter.Placed] = []
        var failed: [String] = []
        for (url, id) in chosen {
            do {
                try SafeFile.checkMayRemove(url.path)
                guard let id else { throw CocoaError(.fileNoSuchFile) }
                if let t = try SafeFile.trash(url, expected: id) { moved.append(.init(from: url, to: t, id: SafeFile.identity(t.path))) }
            } catch {
                failed.append(L("“%@”: %@", FileItem.visible(url.lastPathComponent), explain(error)))
            }
        }
        if !moved.isEmpty {
            let undo = model.undoManager
            undo?.registerUndo(withTarget: AppModel.shared) { _ in
                MainActor.assumeIsolated {
                    putBack(moved)
                    model.refresh()
                }
            }
            undo?.setActionName(L("Move to Trash|undo"))
        }
        if !failed.isEmpty { alert(L("Some items couldn't be moved to the Trash."), info: listed(failed)) }
        model.refresh()
    }

    /// Up to ten lines for a message, and how many more there are.
    static func listed(_ lines: [String]) -> String {
        lines.prefix(10).joined(separator: "\n") + (lines.count > 10 ? "\n" + L("and %@ more", Format.count(lines.count - 10)) : "")
    }

    /// Shift+Delete: delete without the Trash, after asking. The question
    /// names the items, and only the very items it named are deleted.
    static func deletePermanently(_ urls: [URL], model: ExplorerModel) {
        guard !urls.isEmpty else { return }
        let chosen = urls.map { ($0, SafeFile.identity($0.path)) }
        let refused = urls.compactMap { u -> String? in
            do { try SafeFile.checkMayRemove(u.path); return nil } catch {
                return L("“%@”: %@", FileItem.visible(u.lastPathComponent), explain(error))
            }
        }
        // One that must stay means nothing is deleted: the selection isn't
        // what was meant.
        guard refused.isEmpty else {
            alert(L("Some items couldn't be deleted."), info: listed(refused))
            return
        }
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = urls.count == 1
            ? L("Permanently delete “%@”?", FileItem.visible(urls[0].lastPathComponent))
            : L("Permanently delete these %@ items?", Format.count(urls.count))
        a.informativeText = (urls.count == 1 ? "" : listed(urls.map { FileItem.visible($0.lastPathComponent) }) + "\n\n")
            + L("This can't be undone. The items won't go to the Trash.")
        let delete = a.addButton(withTitle: L("Delete"))
        delete.hasDestructiveAction = true
        let cancel = a.addButton(withTitle: L("Cancel"))
        // Return means Cancel here; deleting takes a click.
        delete.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        guard a.runModal() == .alertFirstButtonReturn else { return }
        var failed: [String] = []
        for (url, id) in chosen {
            do {
                guard let id else { throw CocoaError(.fileNoSuchFile) }
                try SafeFile.deleteForGood(url.path, expected: id)
            } catch { failed.append(L("“%@”: %@", FileItem.visible(url.lastPathComponent), explain(error))) }
        }
        if !failed.isEmpty { alert(L("Some items couldn't be deleted."), info: listed(failed)) }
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

    /// Moves items back where they came from, each only if it's still the
    /// very item that was put there and only if its old place is free.
    /// Then says which were left alone. Returns the ones that went back,
    /// as moves that Redo can reverse.
    @discardableResult
    private static func putBack(_ items: [FileOperationCenter.Placed]) -> [FileOperationCenter.Placed] {
        var back: [FileOperationCenter.Placed] = []
        var left: [String] = []
        for p in items.reversed() {
            do {
                guard let id = p.id, SafeFile.identity(p.to.path) == id else { throw SafeFile.Refusal.changed }
                try SafeFile.move(p.to.path, to: p.from.path)
                back.append(.init(from: p.to, to: p.from, id: SafeFile.identity(p.from.path)))
            } catch {
                left.append(L("“%@”: %@", FileItem.visible(p.to.lastPathComponent), explain(error)))
            }
        }
        if !left.isEmpty { alert(L("Some items couldn't be put back, so they were left where they are."), info: listed(left)) }
        return back.reversed()
    }

    static func registerRenameUndo(from: URL, to: URL, undo: UndoManager?) {
        registerPutBack([.init(from: from, to: to, id: SafeFile.identity(to.path))], name: L("Rename|undo"), undo: undo)
    }

    /// Undo that moves items back, and Redo that moves them again.
    private static func registerPutBack(_ items: [FileOperationCenter.Placed], name: String, undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            MainActor.assumeIsolated {
                let back = putBack(items)
                if !back.isEmpty { registerPutBack(back, name: name, undo: undo) }
            }
        }
        undo?.setActionName(name)
    }

    /// `restoring` lists items that Replace sent to the Trash; undo puts
    /// them back once the new items are out of the way.
    static func registerMoveUndo(_ items: [FileOperationCenter.Placed], restoring: [FileOperationCenter.Replaced] = [], undo: UndoManager?) {
        func onOneDrive(_ p: FileOperationCenter.Placed) -> Bool {
            var a = stat(), b = stat()
            return lstat(p.to.path, &a) == 0 && stat(p.from.deletingLastPathComponent().path, &b) == 0 && a.st_dev == b.st_dev
        }
        if restoring.isEmpty && items.allSatisfy(onOneDrive) {
            registerPutBack(items, name: L("Move|undo"), undo: undo)
            return
        }
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            MainActor.assumeIsolated {
                let near = items.filter(onOneDrive), far = items.filter { !onOneDrive($0) }
                putBack(near)
                let restore = { @MainActor in _ = putBack(restoring.map { .init(from: $0.original, to: $0.trashed, id: $0.id) }) }
                // Back to another drive: the same careful move as any other,
                // which never replaces anything and removes a copy only
                // once it has been checked.
                let same = far.filter { $0.id != nil && SafeFile.identity($0.to.path) == $0.id }
                let groups = Dictionary(grouping: same, by: { $0.from.deletingLastPathComponent() })
                var waiting = groups.count
                if waiting == 0 { restore() }
                for (folder, group) in groups {
                    let names = Dictionary(group.map { ($0.to.standardizedFileURL.path, $0.from.lastPathComponent) }, uniquingKeysWith: { a, _ in a })
                    AppModel.shared.operations.transfer(group.map(\.to), to: folder, move: true, undo: nil, names: names) { _ in
                        // What Replace put in the Trash comes back once the
                        // new items have left its place.
                        waiting -= 1
                        if waiting == 0 { restore() }
                    }
                }
            }
        }
        undo?.setActionName(L("Move|undo"))
    }

    /// Undo of a copy moves the copies to the Trash, each only if it's
    /// still the one that was made.
    static func registerCopyUndo(_ made: [FileOperationCenter.Placed], restoring: [FileOperationCenter.Replaced] = [], undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            MainActor.assumeIsolated {
                var left: [String] = []
                for m in made {
                    do {
                        guard let id = m.id else { throw SafeFile.Refusal.changed }
                        guard SafeFile.identity(m.to.path) == id else { throw SafeFile.Refusal.changed }
                        try SafeFile.trash(m.to, expected: id)
                    } catch { left.append(L("“%@”: %@", FileItem.visible(m.to.lastPathComponent), explain(error))) }
                }
                putBack(restoring.map { .init(from: $0.original, to: $0.trashed, id: $0.id) })
                if !left.isEmpty { alert(L("Some items couldn't be undone, so they were left where they are."), info: listed(left)) }
            }
        }
        undo?.setActionName(L("Copy|undo"))
    }

    /// Undo of New Folder and New Text Document: to the Trash, but only
    /// while it's still empty. Once something is in it, it stays.
    static func registerCreateUndo(_ url: URL, name: String, undo: UndoManager?) {
        let id = SafeFile.identity(url.path)
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            MainActor.assumeIsolated {
                guard let id, SafeFile.identity(url.path) == id, SafeFile.isEmpty(url.path) else {
                    let name = FileItem.visible(url.lastPathComponent)
                    alert(SafeFile.isFolder(url.path) ? L("“%@” isn't empty any more, so it was left where it is.", name)
                        : L("“%@”: %@", name, explain(SafeFile.Refusal.changed)))
                    return
                }
                _ = try? SafeFile.trash(url, expected: id)
            }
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
        // Made in a private folder, then moved to a free name: an archive
        // that's there already is never added to or replaced.
        let stage: SafeFile.Stage
        do { stage = try SafeFile.Stage(in: dir.path) } catch {
            alert(L("Couldn't compress."), info: explain(error))
            return
        }
        let archive = stage.item("archive.zip")
        let made = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let settle: @Sendable () throws -> Void = {
            let path = try SafeFile.place(archive) { _ in uniqueURL(for: dir.appendingPathComponent(name), copySuffix: false).path }
            made.withLock { $0 = URL(fileURLWithPath: path) }
        }
        let cleanup: @Sendable () -> Void = { stage.remove() }
        let finish: @MainActor (Bool, String) -> Void = { ok, output in
            if ok { model.reload(select: made.withLock { $0 }.map { [$0] }) } else if !output.isEmpty { alert(L("Couldn't compress."), info: output) }
        }

        if items.count == 1 {
            // A folder keeps its name inside the archive. A single file is stored
            // on its own, without the name of the folder it was in.
            let keepParent = FileItem.isDirectory(first) ? ["--keepParent"] : []
            run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc"] + keepParent + [first.path, archive],
                in: dir, title: L("Compressing…"), settle: settle, cleanup: cleanup, done: finish)
        } else if oneFolder {
            // "./" keeps a file name that starts with "-" from being read as an option.
            run("/usr/bin/zip", ["-r", "-y", "-q", archive] + items.map { "./" + $0.lastPathComponent },
                in: dir, title: L("Compressing…"), settle: settle, cleanup: cleanup, done: finish)
        } else {
            // Copies in the same private folder (clones on APFS, so they take
            // no extra space), then archive that folder's contents.
            let together = stage.item("contents")
            let gather: @Sendable () throws -> Void = {
                try FileManager.default.createDirectory(atPath: together, withIntermediateDirectories: false)
                let copier = FileCopier()
                for u in items {
                    let outcome = try copier.copy(u.path, into: together) { ready, _ in
                        _ = try SafeFile.placeCopy(ready) { _ in
                            uniqueURL(for: URL(fileURLWithPath: together).appendingPathComponent(u.lastPathComponent), copySuffix: false).path
                        }
                    }
                    if outcome == .partial, let s = copier.skipped.first { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: L("%@: %@", FileItem.visible(s.path), s.reason)]) }
                }
            }
            run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", together, archive], in: dir,
                title: L("Compressing…"), prepare: gather, settle: settle, cleanup: cleanup, done: finish)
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
        if base.isEmpty || base == "." || base == ".." { base = L("Archive|file name") }
        // Unpacked in a private folder, then moved to a free name, so it
        // can't add to or replace anything that's there, and one that fails
        // half-way leaves nothing behind.
        let stage: SafeFile.Stage
        do { stage = try SafeFile.Stage(in: dir.path) } catch {
            alert(L("Couldn't extract “%@”.", FileItem.visible(url.lastPathComponent)), info: explain(error))
            return
        }
        let inside = stage.item("contents")
        let name = base
        let made = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let prepare: @Sendable () throws -> Void = {
            try FileManager.default.createDirectory(atPath: inside, withIntermediateDirectories: false)
        }
        let settle: @Sendable () throws -> Void = {
            let path = try SafeFile.place(inside) { _ in uniqueURL(for: dir.appendingPathComponent(name), copySuffix: false).path }
            made.withLock { $0 = URL(fileURLWithPath: path) }
        }
        let isZip = url.pathExtension.lowercased() == "zip"
        let tool = isZip ? "/usr/bin/ditto" : "/usr/bin/tar"
        let args = isZip ? ["-x", "-k", url.path, inside] : ["-x", "-f", url.path, "-C", inside]
        run(tool, args, in: dir, title: L("Extracting…"), prepare: prepare, settle: settle, cleanup: { stage.remove() }) { ok, output in
            if ok, let u = made.withLock({ $0 }) { model.navigate(to: u) } else if !output.isEmpty {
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
    /// `settle` runs only if it worked, to move the result into place;
    /// `cleanup` always runs.
    /// When stopped, `done` gets an empty message and shows no alert.
    private static func run(_ tool: String, _ args: [String], in dir: URL, title: String,
                            prepare: (@Sendable () throws -> Void)? = nil,
                            settle: (@Sendable () throws -> Void)? = nil,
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
                // Nothing from this app's own environment: ZIPOPT, PATH and the
                // like could make a tool run another program, which would then
                // have this app's access to files.
                p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
                                 "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8"]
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
                if ok { try settle?() }
            } catch {
                ok = false
                message = FileActions.explain(error)
            }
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
                made.append(URL(fileURLWithPath: try SafeFile.writeAlias(data, to: alias)))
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
