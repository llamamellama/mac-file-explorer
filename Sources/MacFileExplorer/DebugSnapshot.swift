#if DEBUG
import AppKit
import ExplorerCore
import FileProvider

/// Debug builds only. Saves pictures of the app's own windows, which needs no
/// Screen Recording permission, so the UI can be checked from a script:
///
///   MFE_SUPPORT_DIR=/tmp/mfe .build/debug/MacFileExplorer -didOnboard YES \
///       --snapshot /tmp/shots --path ~/Documents --search "report" --quit
///
/// `--recapture <seconds>` waits after the folder shot and takes another.
/// `--settings` also opens Settings and takes a picture of it.
/// `-appLanguage ja` with MFE_LOCALIZATION_DIR=<repo>/Localization shows a language.
/// `--copy-into <folder> <file>...` copies the files there and prints where
/// each one went, then quits. `--move-into` moves them instead.
@MainActor
enum DebugSnapshot {
    private static var started = false
    private static let args = CommandLine.arguments

    private static func value(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func attach(_ model: ExplorerModel) {
        if let i = args.firstIndex(where: { $0 == "--copy-into" || $0 == "--move-into" }), i + 2 < args.count, !started {
            started = true
            setvbuf(stdout, nil, _IOLBF, 0)
            FileOperationCenter.logToConsole = true
            print("transfer: starting")
            let dest = URL(fileURLWithPath: args[i + 1])
            let files = args[(i + 2)...].prefix { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) }
            AppModel.shared.operations.transfer(files, to: dest, move: args[i] == "--move-into", undo: nil) { placed in
                for u in placed { print("placed:", u.path) }
                exit(0)
            }
            return
        }
        guard let dir = value("--snapshot"), !started else { return }
        started = true
        Task { @MainActor in
            for _ in 0..<240 {
                if case .ready = AppModel.shared.indexStatus.phase, !AppModel.shared.indexStatus.isAddingProtectedFolders { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            try? await Task.sleep(for: .seconds(1.5))
            capture(dir, "1-start")
            if let path = value("--path") {
                model.go(toPath: path)
                try? await Task.sleep(for: .seconds(1.5))
                capture(dir, "2-folder")
                // Switch views in turn and capture each: `--views details,columns`.
                if let list = value("--views") {
                    for (k, name) in list.split(separator: ",").enumerated() {
                        if let mode = ViewMode(rawValue: String(name)) { model.setViewMode(mode) }
                        try? await Task.sleep(for: .seconds(1.2))
                        capture(dir, "2-view\(k)-\(name)")
                    }
                }
                // Time for a script to change files in the folder.
                if let wait = value("--recapture").flatMap(Double.init) {
                    try? await Task.sleep(for: .seconds(wait))
                    capture(dir, "2-folder-again")
                }
            }
            if let text = value("--search") {
                model.searchText = text
                model.runSearch(force: true)
                try? await Task.sleep(for: .seconds(2))
                model.list?.select(items: IndexSet(integer: 0))
                model.pane = .details
                try? await Task.sleep(for: .seconds(1))
                capture(dir, "3-search")
                print("search: \(model.searchSummary) | rows \(model.listData.count) | warnings \(model.searchWarnings)")
            }
            if args.contains("--properties"), !model.selectedURLs.isEmpty {
                model.propertiesTarget = .init(urls: model.selectedURLs)
                try? await Task.sleep(for: .seconds(2))
                capture(dir, "4-properties")
                model.propertiesTarget = nil
            }
            // `--batch-rename` selects everything and opens Rename Items.
            if args.contains("--batch-rename") {
                model.list?.select(items: IndexSet(integersIn: 0..<model.listData.count))
                try? await Task.sleep(for: .seconds(0.5))
                model.list?.beginRenameSelection()
                try? await Task.sleep(for: .seconds(1.5))
                capture(dir, "8-rename")
                model.batchRenameTarget = nil
                try? await Task.sleep(for: .seconds(0.5))
            }
            // `--rename-suffix " v2"` renames everything in the folder the way
            // Rename Items does, prints the folder, then undoes it.
            if let suffix = value("--rename-suffix"), let folder = model.currentFolder {
                setvbuf(stdout, nil, _IOLBF, 0)
                @MainActor func listing(_ when: String) {
                    let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
                    print("rename: \(when): " + names.joined(separator: " | "))
                }
                listing("before")
                let urls = model.listData.urls(IndexSet(integersIn: 0..<model.listData.count))
                let names = urls.map { u -> String in
                    let n = u.lastPathComponent as NSString
                    return n.pathExtension.isEmpty ? n as String + suffix : n.deletingPathExtension + suffix + "." + n.pathExtension
                }
                BatchRenamer.rename(urls, to: names, undo: model.undoManager) { renamed in
                    print("rename: done \(renamed?.count ?? -1)")
                }
                try? await Task.sleep(for: .seconds(1.5))
                listing("after")
                print("rename: undo \(model.undoManager?.undoActionName ?? "none")")
                model.undoManager?.undo()
                try? await Task.sleep(for: .seconds(1))
                listing("undone")
                print("rename: redo \(model.undoManager?.redoActionName ?? "none")")
                model.undoManager?.redo()
                try? await Task.sleep(for: .seconds(1))
                listing("redone")
                model.undoManager?.undo()
                try? await Task.sleep(for: .seconds(1))
                listing("final")
            }
            // `--tag-toggle Work` selects everything, prints the Tags menu,
            // chooses that tag, prints each item's tags, then undoes it.
            if let name = value("--tag-toggle") {
                setvbuf(stdout, nil, _IOLBF, 0)
                model.list?.select(items: IndexSet(integersIn: 0..<model.listData.count))
                try? await Task.sleep(for: .seconds(0.5))
                @MainActor func printTags(_ when: String) {
                    for u in model.selectedURLs {
                        print("tags: \(when) \(u.lastPathComponent): " + FinderTags.read(path: u.path).map { "\($0.name)/\($0.color)" }.joined(separator: ", "))
                    }
                }
                let menu = TagUI.menuItem(for: model.selectedItems, model: model).submenu!
                for item in menu.items where !item.isSeparatorItem {
                    print("tags: menu \(item.title) \(item.state == .on ? "on" : item.state == .mixed ? "mixed" : "off")\(item.isEnabled ? "" : " disabled")")
                }
                printTags("before")
                if let i = menu.items.firstIndex(where: { $0.title == name }) { menu.performActionForItem(at: i) }
                try? await Task.sleep(for: .seconds(1))
                printTags("after")
                capture(dir, "7-tagged")
                print("tags: undo \(model.undoManager?.undoActionName ?? "none")")
                model.undoManager?.undo()
                try? await Task.sleep(for: .seconds(1))
                printTags("undone")
                print("tags: sidebar " + AppModel.shared.tagsInUse.map { "\($0.name)/\($0.color)" }.joined(separator: ", "))
            }
            // `--ui-test` drives the window with real key presses and clicks
            // (the app must be in front: run it as an app, not from a shell).
            if args.contains("--ui-test") { await uiTest(model, dir: dir) }
            // `--cloud-test` makes one file in iCloud Drive, checks Remove
            // Download, Quick Look, copying and Download Now on it, and
            // deletes it.
            if args.contains("--cloud-test") { await cloudTest(model, dir: dir) }
            // `--cloud-probe <file>` prints what iCloud and the File Provider
            // say about a file, changing nothing.
            if let path = value("--cloud-probe") { await cloudProbe(URL(fileURLWithPath: path)) }
            // `--jump "docs|sort by|~/Pro"` opens the finder from the Go menu,
            // types each query in turn, prints the rows and captures them.
            // `--jump-pick N` then picks row N of the last query.
            if let list = value("--jump") {
                setvbuf(stdout, nil, _IOLBF, 0)
                // Menus follow the window in front, so bring this one there.
                NSApp.activate(ignoringOtherApps: true)
                model.window?.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(0.5))
                if let (menu, i) = menuItem(titled: MenuCommands.finderTitle, in: NSApp.mainMenu) {
                    menu.update()
                    print("jump: menu item enabled \(menu.items[i].isEnabled), active \(NSApp.isActive), key \(model.window?.isKeyWindow ?? false)")
                    menu.performActionForItem(at: i)
                }
                try? await Task.sleep(for: .seconds(1))
                if model.jumpPalette == nil {
                    // The menu item is off when this window isn't in front,
                    // as when a script starts the app behind another one.
                    print("jump: opening directly")
                    model.showJumpPalette()
                    try? await Task.sleep(for: .seconds(1))
                }
                for (k, q) in list.split(separator: "|", omittingEmptySubsequences: false).enumerated() {
                    model.jumpPalette?.query = String(q)
                    try? await Task.sleep(for: .seconds(1.5))
                    guard let p = model.jumpPalette else { print("jump: not open"); break }
                    print("jump: query \"\(q)\" folders \(p.folderCount) rows \(p.rows.count)")
                    for r in p.rows.prefix(12) {
                        print("jump:   \(r.title) | \(r.detail) | \(r.shortcut)\(r.enabled ? "" : " | disabled")")
                    }
                    capture(dir, "6-jump\(k)")
                }
                if let n = value("--jump-pick").flatMap(Int.init), let p = model.jumpPalette, p.rows.indices.contains(n) {
                    print("jump: picking \(p.rows[n].title)")
                    model.pendingJump = p.rows[n].target
                    model.jumpPalette = nil
                    try? await Task.sleep(for: .seconds(1.5))
                    print("jump: windows " + NSApp.windows.filter(\.isVisible).map { "\"\($0.title)\"" }.joined(separator: ", "))
                    print("jump: now at \(model.currentFolder?.path ?? "This Mac"), view \(model.viewMode.rawValue), sheet \(model.jumpPalette != nil || model.propertiesTarget != nil)")
                    capture(dir, "6-jump-picked")
                }
            }
            if args.contains("--settings") {
                // The app menu's Settings… item (⌘,).
                if let appMenu = NSApp.mainMenu?.items.first?.submenu,
                   let item = appMenu.items.first(where: { $0.keyEquivalent == "," }) {
                    appMenu.performActionForItem(at: appMenu.index(of: item))
                }
                try? await Task.sleep(for: .seconds(1.5))
                capture(dir, "5-settings")
            }
            if args.contains("--quit") {
                try? await Task.sleep(for: .seconds(1))
                AppModel.shared.indexService.saveNow()
                exit(0)
            }
        }
    }

    private static func cloudProbe(_ url: URL) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
                                         .ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey]
        do {
            let v = try url.resourceValues(forKeys: keys)
            print("probe: ubiquitous \(v.isUbiquitousItem.map(String.init) ?? "nil") uploaded \(v.ubiquitousItemIsUploaded.map(String.init) ?? "nil") uploading \(v.ubiquitousItemIsUploading.map(String.init) ?? "nil") status \(v.ubiquitousItemDownloadingStatus?.rawValue ?? "nil")")
        } catch { print("probe: resource values failed: \(error)") }
        print("probe: FileManager says ubiquitous \(FileManager.default.isUbiquitousItem(at: url))")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            NSFileProviderManager.getIdentifierForUserVisibleFile(at: url) { item, domain, error in
                print("probe: provider item \(item?.rawValue ?? "nil") domain \(domain?.rawValue ?? "nil") error \(error.map { "\(($0 as NSError).domain) \(($0 as NSError).code) \($0.localizedDescription)" } ?? "none")")
                c.resume()
            }
        }
        do {
            let domains = try await NSFileProviderManager.domains()
            print("probe: domains \(domains.map { "\($0.identifier.rawValue) (\($0.displayName))" })")
        } catch { print("probe: domains failed: \((error as NSError).domain) \((error as NSError).code) \(error.localizedDescription)") }
    }

    // MARK: - Cloud test

    private static func cloudTest(_ model: ExplorerModel, dir: String) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        func say(_ s: String) { print("cloud: " + s) }
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        let file = drive.appendingPathComponent("mfe-cloud-test.txt")
        func fresh() -> URL { URL(fileURLWithPath: file.path) }
        func uploaded() -> Bool { (try? fresh().resourceValues(forKeys: [.ubiquitousItemIsUploadedKey]))?.ubiquitousItemIsUploaded == true }
        func dataless() -> Bool { var st = stat(); return lstat(file.path, &st) == 0 && Dataless.check(st) }
        func wait(_ seconds: Double, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(500)) }
            return done()
        }
        guard FileManager.default.fileExists(atPath: drive.path) else { say("no iCloud Drive here"); return }
        guard !FileManager.default.fileExists(atPath: file.path) else { say("a test file is already there; stopping"); return }
        let text = String(repeating: "Mac File Explorer cloud test.\n", count: 7_000)
        do { try Data(text.utf8).write(to: file) } catch { say("couldn't write: \(error.localizedDescription)"); return }
        defer {
            try? FileManager.default.removeItem(at: file)
            say("deleted the test file: \(!FileManager.default.fileExists(atPath: file.path))")
        }
        say("made the test file (\(text.utf8.count / 1024) KB); waiting for the upload")
        say("uploaded: \(await wait(1500, uploaded))")

        // A change that hasn't finished uploading must not be thrown away.
        if let h = FileHandle(forWritingAtPath: file.path) {
            h.seekToEndOfFile()
            h.write(Data("A change not uploaded yet.\n".utf8))
            try? h.close()
        }
        let refused = await CloudFiles.evict(file)
        say("Remove Download right after a change: \(refused.map { "refused (\($0))" } ?? "done"), file still here: \(!dataless())")
        say("uploaded again: \(await wait(1500, uploaded))")

        let problem = await CloudFiles.evict(file)
        say("Remove Download once uploaded: \(problem ?? "done")")
        say("now only in the cloud: \(await wait(60, dataless)), shown as cloud-only: \(FileItem(url: fresh()).isCloudOnly)")
        say("its name and size stay: \(FileManager.default.fileExists(atPath: file.path)), \(FileItem(url: fresh()).size ?? -1) bytes")

        // Quick Look with the panel already open shows a placeholder.
        model.navigate(to: drive, select: [file])
        _ = await wait(10) { model.selectedURLs.contains { $0.lastPathComponent == file.lastPathComponent } }
        let preview = model.list?.previewPanel(nil, previewItemAt: 0)
        say("Quick Look item: \(preview.map { String(describing: Swift.type(of: $0)) } ?? "none") \"\((preview?.previewItemTitle) ?? "")\"")
        say("still only in the cloud after that: \(dataless())")

        // Copying asks first (answered No here) and copies nothing.
        let dest = URL(fileURLWithPath: dir).appendingPathComponent("copy-dest", isDirectory: true)
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        var placed: [URL]?
        AppModel.shared.operations.transfer([file], to: dest, move: false, undo: nil) { placed = $0 }
        _ = await wait(30) { placed != nil }
        say("copy after No: placed \(placed?.count ?? -1), copied file exists: \(FileManager.default.fileExists(atPath: dest.appendingPathComponent(file.lastPathComponent).path)), still only in the cloud: \(dataless())")

        // Download Now brings it back.
        CloudFiles.download([file], model: model)
        say("Download Now: downloaded \(await wait(180) { !dataless() }), shown as cloud-only: \(FileItem(url: fresh()).isCloudOnly)")
        let back = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        say("contents intact, with the change: \(back.hasPrefix("Mac File Explorer cloud test.") && back.hasSuffix("A change not uploaded yet.\n"))")
        if let start = model.backStack.last?.url { model.navigate(to: start) }
    }

    /// File operations as the app does them, in the folder shown.
    private static func fileTest(_ model: ExplorerModel, say: (String) -> Void, wait: (Double, () -> Bool) async -> Bool,
                                 key: (String, UInt16, NSEvent.ModifierFlags) -> Void) async {
        guard let dir = model.currentFolder else { return }
        let ops = AppModel.shared.operations
        func p(_ n: String) -> URL { dir.appendingPathComponent(n) }
        func has(_ n: String) -> Bool { SafeFile.exists(p(n).path) }
        func text(_ n: String) -> String? { try? String(contentsOf: p(n), encoding: .utf8) }
        func pause(_ s: Double = 0.7) async { try? await Task.sleep(for: .seconds(s)) }
        NSApp.activate(ignoringOtherApps: true)
        model.window?.makeKeyAndOrderFront(nil)
        _ = await wait(3) { NSApp.isActive && model.window?.isKeyWindow == true }
        await pause()

        // Command-Delete while renaming clears the text, not the file.
        model.list?.focus()
        if let row = model.listData.row(of: p("keep.txt")) { model.list?.select(items: IndexSet(integer: row)) }
        await pause(0.3)
        key("\u{F705}", 120, [.function])
        let editing = await wait(2) { model.window?.firstResponder is NSTextView }
        key("\u{7f}", 51, [.command])
        await pause()
        let left = (model.window?.firstResponder as? NSTextView)?.string ?? "(not editing)"
        say("⌘⌫ while renaming: editing \(editing), text now \"\(left)\", file still here \(has("keep.txt"))")
        key("\u{1b}", 53, [])
        await pause()

        // Move, with undo and redo; then undo once something took the name.
        var ended = false
        ops.transfer([p("a.txt")], to: p("sub"), move: true, undo: model.undoManager) { _ in ended = true }
        _ = await wait(3) { ended }
        await pause(0.2)
        say("moved: \(!has("a.txt") && has("sub/a.txt"))")
        model.undoManager?.undo(); await pause(0.3)
        say("undone: \(has("a.txt") && !has("sub/a.txt"))")
        model.undoManager?.redo(); await pause(0.3)
        say("redone: \(!has("a.txt") && has("sub/a.txt"))")

        // Copy into the same folder, then compress and extract.
        ended = false
        ops.transfer([p("folder")], to: dir, move: false, undo: nil) { _ in ended = true }
        _ = await wait(3) { ended }
        say("copied beside itself: \(text("folder - Copy/x.txt") ?? "missing"), original \(text("folder/x.txt") ?? "missing")")
        try? Data("mine".utf8).write(to: p("folder.zip"))
        FileActions.compress([p("folder")], model: model)
        _ = await wait(5) { has("folder (2).zip") }
        say("compressed to a free name: \(has("folder (2).zip")), the one there is untouched: \(text("folder.zip") == "mine")")
        FileActions.compress([p("folder"), p("keep.txt")], model: model)
        _ = await wait(5) { has("Archive.zip") }
        FileActions.compress([p("folder"), p("sub/a.txt")], model: model)
        _ = await wait(5) { has("Archive (2).zip") }
        say("several items: \(has("Archive.zip")), from two folders: \(has("Archive (2).zip"))")
        FileActions.extract(p("Archive (2).zip"), model: model)
        _ = await wait(5) { has("Archive (2)/a.txt") }
        say("extracted: \(text("Archive (2)/a.txt") ?? "missing"), \(text("Archive (2)/folder/x.txt") ?? "missing")")
        await pause()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        say("work folders left behind: \(names.filter { $0.hasPrefix(".mfe") })")

        // Replacing something on another drive (MFE_TEST_OTHER_DRIVE, with
        // MFE_TEST_CONFLICT_REPLACE) with an item that can't be removed
        // here: Undo takes the copy away and brings the old one back.
        if let other = ProcessInfo.processInfo.environment["MFE_TEST_OTHER_DRIVE"].map({ URL(fileURLWithPath: $0) }) {
            func there(_ n: String) -> Bool { SafeFile.exists(other.appendingPathComponent(n).path) }
            FileOperationCenter.logToConsole = true
            ended = false
            ops.transfer([p("held")], to: other, move: true, undo: model.undoManager) { _ in ended = true }
            _ = await wait(5) { ended }
            await pause(0.3)
            say("replaced on another drive: \(there("held/new.txt") && !there("held/old.txt")), original kept whole: \(has("held/new.txt") && has("held/locked.txt"))")
            model.undoManager?.undo(); await pause()
            say("undone: \(there("held/old.txt") && !there("held/new.txt")), original still whole: \(has("held/new.txt") && has("held/locked.txt"))")
        }

        // Watching for changes doesn't keep the app busy.
        func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 }
        let c = cpu(); await pause(3)
        say(String(format: "idle: %.0f%% CPU", (cpu() - c) / 3 * 100))
    }

    // MARK: - UI test

    private static func uiTest(_ model: ExplorerModel, dir: String) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        func say(_ s: String) { print("ui: " + s) }
        func wait(_ seconds: Double = 3, until done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if done() { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return done()
        }
        // As a keyboard sends it: with Shift, both character fields hold the
        // shifted character ("P", ">"), since only Shift isn't ignored.
        func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = [], shifted: String? = nil) {
            guard let w = NSApp.keyWindow else { say("no key window (active \(NSApp.isActive))"); return }
            let c = shifted ?? chars
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods,
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                            context: nil, characters: c, charactersIgnoringModifiers: chars,
                                            isARepeat: false, keyCode: code) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
        }
        func arrow(_ scalar: Int, _ code: UInt16) { key(String(UnicodeScalar(scalar)!), code, [.function, .numericPad]) }
        func type(_ text: String) { for ch in text { key(String(ch), 0) } }
        func click(_ p: NSPoint, in w: NSWindow) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
        }
        if args.contains("--files-only") { return await fileTest(model, say: say, wait: wait, key: { key($0, $1, $2) }) }
        let start = model.currentFolder
        NSApp.activate(ignoringOtherApps: true)
        model.window?.makeKeyAndOrderFront(nil)
        _ = await wait { NSApp.isActive && model.window?.isKeyWindow == true }
        say("active \(NSApp.isActive), key window \(model.window?.isKeyWindow == true)")
        model.setViewMode(.details)
        try? await Task.sleep(for: .seconds(1))
        model.window?.makeFirstResponder(nil)
        model.list?.focus()

        // ⇧⌘P opens the finder; typing filters; Return runs a command that
        // needs this window (switching the view).
        say("window is key window: \(model.window === NSApp.keyWindow), found by key window: \(AppModel.shared.explorer(for: NSApp.keyWindow) != nil)")
        // Shortcuts for items that couldn't be used a moment ago: ⌘I right
        // after launch, ⌘D once something is selected.
        key("i", 34, [.command])
        say("⌘I right after launch opens Properties: \(await wait { model.propertiesTarget != nil })")
        if model.propertiesTarget != nil { model.propertiesTarget = nil; try? await Task.sleep(for: .seconds(0.8)) }
        model.list?.select(items: IndexSet(integer: model.listData.count - 1))
        let before = model.listData.count
        try? await Task.sleep(for: .seconds(0.3))
        key("d", 2, [.command])
        let duplicated = await wait { model.listData.count == before + 1 }
        say("⌘D just after selecting duplicates: \(duplicated)")
        if duplicated {
            // Put the folder back as it was.
            if let copy = model.listData.urls(IndexSet(integersIn: 0..<model.listData.count)).first(where: { $0.lastPathComponent.contains(" - Copy") || $0.lastPathComponent.contains("copy") }) {
                try? FileManager.default.removeItem(at: copy)
                say("removed the duplicate \(copy.lastPathComponent)")
            }
            model.refresh()
            try? await Task.sleep(for: .seconds(1))
        }
        model.list?.select(items: [])
        key("p", 35, [.command, .shift], shifted: "P")
        say("⇧⌘P opens the finder: \(await wait { model.jumpPalette != nil })")
        type("columns")
        _ = await wait { model.jumpPalette?.query == "columns" }
        say("typed: \"\(model.jumpPalette?.query ?? "-")\", top row: \(model.jumpPalette?.selectedRow?.title ?? "-")")
        key("\r", 36)
        let switched = await wait { model.viewMode == .columns && model.jumpPalette == nil }
        say("Return ran View › Columns: \(switched) (view \(model.viewMode.rawValue))")
        capture(dir, "9-ui-columns")

        // Column view keys.
        try? await Task.sleep(for: .seconds(1))
        say("focus after switching views: \(model.list?.debugFocus ?? "-")")
        arrow(NSDownArrowFunctionKey, 125)
        _ = await wait { !model.selectedURLs.isEmpty }
        say("Down selects: \(model.selectedURLs.map(\.lastPathComponent))")
        let selected = model.selectedURLs.first
        arrow(NSRightArrowFunctionKey, 124)
        let went = await wait { model.currentFolder?.lastPathComponent == selected?.lastPathComponent }
        say("Right goes into it: \(went) (now \(model.currentFolder?.lastPathComponent ?? "-"))")
        try? await Task.sleep(for: .seconds(0.8))
        arrow(NSLeftArrowFunctionKey, 123)
        let back = await wait { model.currentFolder?.path == start?.path }
        say("Left goes back: \(back), selected \(model.selectedURLs.map(\.lastPathComponent))")
        try? await Task.sleep(for: .seconds(1))
        if let strip = model.list?.debugStrip, let w = model.window {
            say("side columns: \(strip.debugFolders)")
            let last = strip.debugFolders.count - 2
            if last >= 0, let p = strip.debugPoint(column: last, name: "final") {
                click(p, in: w)
                let clicked = await wait { model.currentFolder?.lastPathComponent == "final" }
                say("click in a side column opens that folder: \(clicked) (now \(model.currentFolder?.lastPathComponent ?? "-"))")
                try? await Task.sleep(for: .seconds(0.8))
                say("focus after the click: \(model.list?.debugFocus ?? "-")")
                arrow(NSDownArrowFunctionKey, 125)
                let moved = await wait { !model.selectedURLs.isEmpty }
                say("Down still moves the main list: \(moved) \(model.selectedURLs.map(\.lastPathComponent))")
            } else {
                say("no side column row named final")
            }
        }
        if let start { model.navigate(to: start) }
        _ = await wait { model.currentFolder?.path == start?.path && !model.isLoading }
        try? await Task.sleep(for: .seconds(1))

        // What VoiceOver reads for names with tags (and cloud marks).
        say("VoiceOver names: \(model.list?.debugAccessibleNames() ?? [])")

        // A shortcut: ⇧⌘. shows hidden items, and again hides them.
        let hidden = model.showHidden
        say("before ⇧⌘.: active \(NSApp.isActive), key \(NSApp.keyWindow != nil)")
        key(".", 47, [.command, .shift], shifted: ">")
        let toggled = await wait { model.showHidden != hidden }
        key(".", 47, [.command, .shift], shifted: ">")
        let restored = await wait { model.showHidden == hidden }
        say("⇧⌘. toggles hidden items: \(toggled), and back: \(restored)")

        // The finder: arrows move, Esc closes.
        key("p", 35, [.command, .shift], shifted: "P")
        _ = await wait { model.jumpPalette != nil }
        type("tag")
        _ = await wait { model.jumpPalette?.query == "tag" }
        try? await Task.sleep(for: .seconds(0.5))
        arrow(NSDownArrowFunctionKey, 125)
        arrow(NSDownArrowFunctionKey, 125)
        _ = await wait { model.jumpPalette?.selected == 2 }
        say("Down twice selects row 3: \(model.jumpPalette?.selected == 2)")
        arrow(NSUpArrowFunctionKey, 126)
        _ = await wait { model.jumpPalette?.selected == 1 }
        say("Up selects row 2: \(model.jumpPalette?.selected == 1)")
        key("\u{1b}", 53)
        say("Esc closes it: \(await wait { model.jumpPalette == nil })")

        // Return before the folders have arrived picks the top folder once
        // they do, not whatever command was on top a moment before.
        try? await Task.sleep(for: .seconds(0.8))
        key("p", 35, [.command, .shift], shifted: "P")
        _ = await wait { model.jumpPalette != nil }
        type("mac file")
        key("\r", 36)
        let jumped = await wait(5) { model.jumpPalette == nil && model.currentFolder?.path != start?.path }
        say("early Return went to: \(jumped ? model.currentFolder?.lastPathComponent ?? "-" : "nowhere") (view \(model.viewMode.rawValue))")
        if let start { model.navigate(to: start) }
        model.setViewMode(.details)
        try? await Task.sleep(for: .seconds(1))
    }

    static func menuItem(titled title: String, in menu: NSMenu?) -> (NSMenu, Int)? {
        guard let menu else { return nil }
        for (i, item) in menu.items.enumerated() {
            if item.title == title { return (menu, i) }
            if let found = menuItem(titled: title, in: item.submenu) { return found }
        }
        return nil
    }

    static func capture(_ dir: String, _ name: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for (i, w) in NSApp.windows.enumerated() where w.isVisible && w.frame.width > 200 {
            guard let view = w.contentView?.superview ?? w.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(i).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
#endif
