import AppKit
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
        init(title: String) { self.title = title }
    }

    private(set) var jobs: [Job] = []
    /// Bumped on progress so views refresh.
    private(set) var tick = 0

    enum ConflictChoice { case replace, keepBoth, skip, stop }

    /// Copies or moves `urls` into `folder`. Calls `done` with the new URLs.
    func transfer(_ urls: [URL], to folder: URL, move: Bool, undo: UndoManager?, done: (([URL]) -> Void)? = nil) {
        let sources = urls.map(\.standardizedFileURL)
        guard !sources.isEmpty else { return }
        let verb = move ? "Moving" : "Copying"
        let job = Job(title: "\(verb) \(Format.items(sources.count)) to “\(FileItem.displayName(folder))”")
        jobs.append(job)
        let dest = folder.standardizedFileURL

        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager()
            var results: [(from: URL, to: URL)] = []
            var errors: [String] = []
            var applyToAll: ConflictChoice?

            outer: for (k, src) in sources.enumerated() {
                if Self.isCancelled(job) { break }
                Self.progress(job, Double(k) / Double(sources.count), src.lastPathComponent)
                var target = dest.appendingPathComponent(src.lastPathComponent)

                if src.deletingLastPathComponent() == dest {
                    if move { continue }  // already here
                    target = FileActions.uniqueURL(for: target, copySuffix: true)
                } else if dest.path.hasPrefix(src.path + "/") || dest == src {
                    errors.append("“\(src.lastPathComponent)” can't be put inside itself.")
                    continue
                } else if fm.fileExists(atPath: target.path) {
                    var choice = applyToAll
                    if choice == nil {
                        let (c, all) = DispatchQueue.main.sync {
                            MainActor.assumeIsolated { FileOperationCenter.askConflict(name: src.lastPathComponent, folder: dest) }
                        }
                        choice = c
                        if all { applyToAll = c }
                    }
                    switch choice! {
                    case .stop: break outer
                    case .skip: continue
                    case .keepBoth: target = FileActions.uniqueURL(for: target, copySuffix: false)
                    case .replace:
                        do { try fm.trashItem(at: target, resultingItemURL: nil) } catch {
                            errors.append("Couldn't replace “\(target.lastPathComponent)”: \(error.localizedDescription)")
                            continue
                        }
                    }
                }
                do {
                    if move { try fm.moveItem(at: src, to: target) } else { try fm.copyItem(at: src, to: target) }
                    results.append((src, target))
                } catch {
                    errors.append("“\(src.lastPathComponent)”: \(FileActions.explain(error))")
                }
            }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let center = AppModel.shared.operations
                    center.jobs.removeAll { $0 === job }
                    if !results.isEmpty {
                        if move {
                            FileActions.registerMoveUndo(results, undo: undo)
                            AppModel.shared.clearCut()
                        } else {
                            FileActions.registerCopyUndo(results.map(\.to), undo: undo)
                        }
                    }
                    if !errors.isEmpty { FileActions.alert("Some items couldn't be \(move ? "moved" : "copied").", info: errors.prefix(8).joined(separator: "\n")) }
                    done?(results.map(\.to))
                }
            }
        }
    }

    func cancel(_ job: Job) { job.cancelled = true }

    nonisolated private static func isCancelled(_ job: Job) -> Bool {
        DispatchQueue.main.sync { job.cancelled }
    }

    nonisolated private static func progress(_ job: Job, _ fraction: Double, _ detail: String) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                job.fraction = fraction
                job.detail = detail
                AppModel.shared.operations.tick += 1
            }
        }
    }

    /// The Windows "Replace or Skip Files" dialog.
    static func askConflict(name: String, folder: URL) -> (ConflictChoice, Bool) {
        let alert = NSAlert()
        alert.messageText = "“\(name)” already exists in “\(FileItem.displayName(folder))”."
        alert.informativeText = "Replace it, keep both (the new one gets a number), or skip it?"
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Stop")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Do this for all remaining conflicts"
        let r = alert.runModal()
        let all = alert.suppressionButton?.state == .on
        switch r {
        case .alertFirstButtonReturn: return (.replace, all)
        case .alertSecondButtonReturn: return (.keepBoth, all)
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
            var candidate = make("\(base) - Copy")
            var n = 2
            while fm.fileExists(atPath: candidate.path) {
                candidate = make("\(base) - Copy (\(n))")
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
            return "You don't have permission."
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
        let url = uniqueURL(for: dir.appendingPathComponent("New folder"), copySuffix: false)
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            registerCreateUndo(url, name: "New Folder", undo: model.undoManager)
            model.reload(select: [url], rename: url)
        } catch {
            alert("Couldn't create a folder here.", info: explain(error))
        }
    }

    static func newTextDocument(in model: ExplorerModel) {
        guard let dir = model.targetFolder else { return }
        let url = uniqueURL(for: dir.appendingPathComponent("New Text Document.txt"), copySuffix: false)
        guard fm.createFile(atPath: url.path, contents: Data()) else {
            alert("Couldn't create a file here.")
            return
        }
        registerCreateUndo(url, name: "New Text Document", undo: model.undoManager)
        model.reload(select: [url], rename: url)
    }

    // MARK: Rename

    /// Returns the new URL, or nil if the rename didn't happen.
    @discardableResult
    static func rename(_ url: URL, to rawName: String, model: ExplorerModel) -> URL? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != url.lastPathComponent else { return nil }
        guard !name.contains("/"), name != ".", name != ".." else {
            alert("A file name can't contain “/”.")
            return nil
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        let oldExt = url.pathExtension, newExt = target.pathExtension
        var isDir: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isDir)
        if !isDir.boolValue, !oldExt.isEmpty, oldExt.lowercased() != newExt.lowercased() {
            let a = NSAlert()
            a.messageText = "Change the extension from “.\(oldExt)” to “\(newExt.isEmpty ? "(none)" : "." + newExt)”?"
            a.informativeText = "If you change a file name extension, the file might open in a different app or become unusable."
            a.addButton(withTitle: "Change")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { return nil }
        }
        if fm.fileExists(atPath: target.path) && target.path.lowercased() != url.path.lowercased() {
            alert("There is already an item named “\(name)” in this folder.")
            return nil
        }
        do {
            try fm.moveItem(at: url, to: target)
            registerRenameUndo(from: url, to: target, undo: model.undoManager)
            if !model.isSearching { model.reload(select: [target]) }
            return target
        } catch {
            alert("Couldn't rename “\(url.lastPathComponent)”.", info: explain(error))
            return nil
        }
    }

    // MARK: Delete

    static func trash(_ urls: [URL], model: ExplorerModel) {
        guard !urls.isEmpty else { return }
        var moved: [(URL, URL)] = []
        var failed: [String] = []
        for url in urls {
            var out: NSURL?
            do {
                try fm.trashItem(at: url, resultingItemURL: &out)
                if let o = out as URL? { moved.append((url, o)) }
            } catch {
                failed.append("“\(url.lastPathComponent)”: \(explain(error))")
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
            undo?.setActionName("Move to Trash")
        }
        if !failed.isEmpty { alert("Some items couldn't be moved to the Trash.", info: failed.joined(separator: "\n")) }
        model.refresh()
    }

    /// Shift+Delete: delete without the Trash, after asking.
    static func deletePermanently(_ urls: [URL], model: ExplorerModel) {
        guard !urls.isEmpty else { return }
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = urls.count == 1
            ? "Permanently delete “\(urls[0].lastPathComponent)”?"
            : "Permanently delete these \(urls.count) items?"
        a.informativeText = "This can't be undone. The items won't go to the Trash."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        var failed: [String] = []
        for url in urls {
            do { try fm.removeItem(at: url) } catch { failed.append("“\(url.lastPathComponent)”: \(explain(error))") }
        }
        if !failed.isEmpty { alert("Some items couldn't be deleted.", info: failed.joined(separator: "\n")) }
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
        pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    // MARK: Undo

    static func registerRenameUndo(from: URL, to: URL, undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            MainActor.assumeIsolated {
                try? FileManager.default.moveItem(at: to, to: from)
                registerRenameUndo(from: to, to: from, undo: undo)
            }
        }
        undo?.setActionName("Rename")
    }

    static func registerMoveUndo(_ pairs: [(from: URL, to: URL)], undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            MainActor.assumeIsolated {
                for p in pairs { try? FileManager.default.moveItem(at: p.to, to: p.from) }
                registerMoveUndo(pairs.map { (from: $0.to, to: $0.from) }, undo: undo)
            }
        }
        undo?.setActionName("Move")
    }

    static func registerCopyUndo(_ created: [URL], undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            for u in created { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) }
        }
        undo?.setActionName("Copy")
    }

    static func registerCreateUndo(_ url: URL, name: String, undo: UndoManager?) {
        undo?.registerUndo(withTarget: AppModel.shared) { _ in
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        undo?.setActionName(name)
    }

    // MARK: Archives

    /// Compress to ZIP. Runs /usr/bin/ditto or /usr/bin/zip directly, with
    /// arguments passed as an array (never through a shell).
    static func compress(_ urls: [URL], model: ExplorerModel) {
        guard let first = urls.first else { return }
        let dir = first.deletingLastPathComponent()
        let name = urls.count == 1 ? "\(first.lastPathComponent).zip" : "Archive.zip"
        let dest = uniqueURL(for: dir.appendingPathComponent(name), copySuffix: false)
        let (tool, args): (String, [String])
        if urls.count == 1 {
            tool = "/usr/bin/ditto"
            args = ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, dest.path]
        } else {
            tool = "/usr/bin/zip"
            // "./" keeps a file name that starts with "-" from being read as an option.
            args = ["-r", "-y", "-q", dest.path] + urls.map { "./" + $0.lastPathComponent }
        }
        run(tool, args, in: dir, title: "Compressing…") { ok, output in
            if ok { model.reload(select: [dest]) } else { alert("Couldn't compress.", info: output) }
        }
    }

    static func extract(_ url: URL, model: ExplorerModel) {
        let dir = url.deletingLastPathComponent()
        var base = url.lastPathComponent
        for suffix in [".tar.gz", ".tar.bz2", ".tar.xz", ".tgz", ".zip", ".tar"] where base.lowercased().hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            break
        }
        let dest = uniqueURL(for: dir.appendingPathComponent(base), copySuffix: false)
        do { try fm.createDirectory(at: dest, withIntermediateDirectories: false) } catch {
            alert("Couldn't create “\(dest.lastPathComponent)”.", info: explain(error))
            return
        }
        let isZip = url.pathExtension.lowercased() == "zip"
        let tool = isZip ? "/usr/bin/ditto" : "/usr/bin/tar"
        let args = isZip ? ["-x", "-k", url.path, dest.path] : ["-x", "-f", url.path, "-C", dest.path]
        run(tool, args, in: dir, title: "Extracting…") { ok, output in
            if ok { model.navigate(to: dest) } else {
                try? FileManager.default.removeItem(at: dest)
                alert("Couldn't extract “\(url.lastPathComponent)”.", info: output)
            }
        }
    }

    static func isArchive(_ url: URL) -> Bool {
        let n = url.lastPathComponent.lowercased()
        return [".zip", ".tar", ".tgz", ".tar.gz", ".tar.bz2", ".tar.xz"].contains { n.hasSuffix($0) }
    }

    private static func run(_ tool: String, _ args: [String], in dir: URL, title: String,
                            done: @escaping @MainActor (Bool, String) -> Void) {
        let center = AppModel.shared.operations
        let job = FileOperationCenter.Job(title: title)
        center.addJob(job)
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.currentDirectoryURL = dir
            let pipe = Pipe()
            p.standardError = pipe
            p.standardOutput = Pipe()
            var ok = false
            do {
                try p.run()
                p.waitUntilExit()
                ok = p.terminationStatus == 0
            } catch {}
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    center.removeJob(job)
                    done(ok, output)
                }
            }
        }
    }

    // MARK: Other

    /// "Create shortcut": a Finder alias next to the item.
    static func makeAlias(_ urls: [URL], model: ExplorerModel) {
        var made: [URL] = []
        for url in urls {
            let alias = uniqueURL(for: url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent) alias"),
                                  copySuffix: false)
            do {
                let data = try url.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
                try URL.writeBookmarkData(data, to: alias)
                made.append(alias)
            } catch {
                alert("Couldn't make an alias of “\(url.lastPathComponent)”.", info: explain(error))
            }
        }
        if !made.isEmpty { model.reload(select: made) }
    }

    static func openInTerminal(_ folder: URL) {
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
        panel.prompt = "Open"
        panel.message = "Choose an app to open the selected items"
        if panel.runModal() == .OK, let app = panel.url { open(urls, with: app) }
    }

    static func connectToServer() {
        let a = NSAlert()
        a.messageText = "Connect to Server"
        a.informativeText = "Enter a server address, for example smb://server/share or afp://server."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "smb://"
        a.accessoryView = field
        a.addButton(withTitle: "Connect")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["smb", "afp", "nfs", "ftp", "vnc", "cifs"].contains(scheme) else {
            alert("That isn't a server address.", info: "Use a form like smb://server/share.")
            return
        }
        NSWorkspace.shared.open(url)
    }
}

extension FileOperationCenter {
    func addJob(_ job: Job) { jobs.append(job) }
    func removeJob(_ job: Job) { jobs.removeAll { $0 === job } }
}
