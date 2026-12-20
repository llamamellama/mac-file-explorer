#if DEBUG
import AppKit
import ExplorerCore

/// Debug builds only. Saves pictures of the app's own windows, which needs no
/// Screen Recording permission, so the UI can be checked from a script:
///
///   MFE_SUPPORT_DIR=/tmp/mfe .build/debug/MacFileExplorer -didOnboard YES \
///       --snapshot /tmp/shots --path ~/Documents --search "report" --quit
@MainActor
enum DebugSnapshot {
    private static var started = false
    private static let args = CommandLine.arguments

    private static func value(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func attach(_ model: ExplorerModel) {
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
