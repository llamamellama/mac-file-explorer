#if DEBUG
import AppKit
import ExplorerCore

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
            }
            if args.contains("--properties"), !model.selectedURLs.isEmpty {
                model.propertiesTarget = .init(urls: model.selectedURLs)
                try? await Task.sleep(for: .seconds(2))
                capture(dir, "4-properties")
                model.propertiesTarget = nil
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
