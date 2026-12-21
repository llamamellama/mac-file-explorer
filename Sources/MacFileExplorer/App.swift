import AppKit
import ExplorerCore
import SwiftUI

@main
struct MacFileExplorerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        // Before any window or menu exists, so macOS's own text (menus, file
        // kinds, dates) is in the app's language too.
        Loc.applyToSystem()
        // Windows read settings as they're created, so defaults come first.
        Pref.register()
    }

    var body: some Scene {
        WindowGroup("Mac File Explorer", id: "explorer", for: WindowRequest.self) { $request in
            ExplorerWindow(request: request)
        }
        .defaultSize(width: 1180, height: 720)
        .commands { ExplorerCommands() }

        Settings {
            SettingsView()
        }
    }
}

/// Asks for a new window or tab, optionally at a folder. The id keeps
/// SwiftUI from reusing an existing window with the same value.
struct WindowRequest: Codable, Hashable {
    var id = UUID()
    var path: String?
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        MainActor.assumeIsolated { AppModel.shared.start() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.indexService.saveNow() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The "+" button in the native tab bar.
    @objc func newWindowForTab(_ sender: Any?) {
        MainActor.assumeIsolated { TabCoordinator.openTab(path: nil, from: NSApp.keyWindow) }
    }
}

/// Opens windows and tabs. New tabs use native macOS window tabs.
@MainActor
enum TabCoordinator {
    static var openWindowAction: OpenWindowAction?
    private static var pendingParents: [UUID: NSWindow] = [:]

    static func openTab(path: String?, from parent: NSWindow?) {
        let request = WindowRequest(path: path)
        if let parent { pendingParents[request.id] = parent }
        openWindowAction?(id: "explorer", value: request)
    }

    static func openWindow(path: String?) {
        openWindowAction?(id: "explorer", value: WindowRequest(path: path))
    }

    /// Called when a window appears. Joins it to its parent's tab group.
    static func attach(_ window: NSWindow, request: WindowRequest?) {
        window.tabbingIdentifier = "MacFileExplorer"
        window.tabbingMode = .automatic
        if let request, let parent = pendingParents.removeValue(forKey: request.id), parent !== window {
            parent.addTabbedWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
        }
    }
}

/// Gives SwiftUI views access to their NSWindow.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = WindowReportingView()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class WindowReportingView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        private weak var reported: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = window, w !== reported {
                reported = w
                let cb = onWindow
                DispatchQueue.main.async { cb?(w) }
            }
        }
    }
}

/// One window: creates its model and connects it to the window.
struct ExplorerWindow: View {
    let request: WindowRequest?
    @ViewState private var model: ExplorerModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Pref.didOnboard) private var didOnboard = false
    @ViewState private var showOnboarding = false

    init(request: WindowRequest?) {
        self.request = request
        let start: Location? = request?.path.map { .folder(URL(fileURLWithPath: $0)) }
        _model = State(initialValue: ExplorerModel(start: start))
    }

    var body: some View {
        ExplorerView(model: model)
            .background(WindowAccessor { window in
                model.window = window
                TabCoordinator.attach(window, request: request)
            })
            .focusedSceneValue(\.explorer, model)
            .navigationTitle(model.title)
            .onAppear {
                TabCoordinator.openWindowAction = openWindow
                if !didOnboard { showOnboarding = true }
                if AppModel.shared.pendingSearchFocus {
                    AppModel.shared.pendingSearchFocus = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.focusSearch() }
                }
                #if DEBUG
                DebugSnapshot.attach(model)
                #endif
            }
            .sheet(isPresented: $showOnboarding) {
                OnboardingView {
                    didOnboard = true
                    showOnboarding = false
                    // macOS may now ask about Desktop, Documents and Downloads.
                    AppModel.shared.indexService.allowProtectedFolders()
                }
            }
    }
}

// MARK: - Focused model

struct ExplorerFocusKey: FocusedValueKey {
    typealias Value = ExplorerModel
}

extension FocusedValues {
    var explorer: ExplorerModel? {
        get { self[ExplorerFocusKey.self] }
        set { self[ExplorerFocusKey.self] = newValue }
    }
}

// MARK: - Updates

/// The app never checks for updates itself, since it makes no network
/// connections. This shows the installed version and opens the Releases page
/// in the browser if the user asks.
@MainActor
enum AppLinks {
    static let releases = URL(string: "https://github.com/llamamellama/mac-file-explorer/releases/latest")!

    static func checkForUpdates() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let alert = NSAlert()
        alert.messageText = version.map { L("You have version %@.", $0) } ?? L("This is a development build.")
        alert.informativeText = L("The newest version is on the project's Releases page on GitHub. Mac File Explorer doesn't check for you, because it makes no network connections.\n\nOpen the page in your browser?")
        alert.addButton(withTitle: L("Open Releases Page"))
        alert.addButton(withTitle: L("Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(releases) }
    }
}

// MARK: - Menu bar

struct ExplorerCommands: Commands {
    @FocusedValue(\.explorer) private var model

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(L("Check for Updates…")) { AppLinks.checkForUpdates() }
        }
        CommandGroup(after: .newItem) {
            Button(L("New Tab")) { TabCoordinator.openTab(path: nil, from: NSApp.keyWindow) }
                .keyboardShortcut("t")
            Button(L("Duplicate Tab")) { TabCoordinator.openTab(path: model?.currentFolder?.path, from: model?.window) }
                .disabled(model == nil)
            Divider()
            Button(L("New Folder")) { if let m = model { FileActions.newFolder(in: m) } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(model?.targetFolder == nil)
            Button(L("New Text Document")) { if let m = model { FileActions.newTextDocument(in: m) } }
                .disabled(model?.targetFolder == nil)
            Button(L("Duplicate")) { if let m = model { FileActions.duplicate(m.selectedURLs, model: m) } }
                .keyboardShortcut("d")
                .disabled(model?.selectedRows.isEmpty ?? true)
            Divider()
            Button(L("Open")) { model?.openSelection() }
                .keyboardShortcut("o")
                .disabled(model?.selectedRows.isEmpty ?? true)
            Button(L("Open File Location")) { model?.openFileLocation() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(!(model?.isSearching ?? false) || (model?.selectedRows.isEmpty ?? true))
            Button(L("Properties")) { if let m = model { m.propertiesTarget = .init(urls: m.selectedURLs.isEmpty ? (m.currentFolder.map { [$0] } ?? []) : m.selectedURLs) } }
                .keyboardShortcut("i")
                .disabled(model == nil)
            Divider()
            Button(L("Compress to ZIP File")) { if let m = model { FileActions.compress(m.selectedURLs, model: m) } }
                .disabled(model?.selectedRows.isEmpty ?? true)
            Button(L("Move to Trash")) { if let m = model { FileActions.trash(m.selectedURLs, model: m) } }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model?.selectedRows.isEmpty ?? true)
            Button(L("Delete Permanently…")) { if let m = model { FileActions.deletePermanently(m.selectedURLs, model: m) } }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(model?.selectedRows.isEmpty ?? true)
            Divider()
            Button(L("Connect to Server…")) { FileActions.connectToServer() }
                .keyboardShortcut("k")
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L("Copy as Path")) { if let m = model { FileActions.copyPaths(m.selectedURLs) } }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(model?.selectedRows.isEmpty ?? true)
            Button(L("Select None")) { model?.list?.select(items: []) }
                .keyboardShortcut("a", modifiers: [.command, .option])
            Button(L("Invert Selection")) { model?.list?.invertSelection() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button(L("Rename")) { model?.list?.beginRenameSelection() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(model?.selectedRows.count != 1)
            Divider()
            Button(L("Find")) { model?.focusSearch() }
                .keyboardShortcut("f")
            Button(L("Search This Mac")) {
                model?.searchScope = .thisMac
                model?.focusSearch()
            }
            .keyboardShortcut("e")
        }

        CommandGroup(before: .sidebar) {
            ForEach(ViewMode.allCases) { mode in
                Button(mode.title) { model?.setViewMode(mode) }
                    .keyboardShortcut(KeyEquivalent(mode.shortcut), modifiers: .command)
            }
            Divider()
            Button(L("Larger Icons")) { if let m = model, let v = m.viewMode.larger { m.setViewMode(v) } }
                .keyboardShortcut("=")
            Button(L("Smaller Icons")) { if let m = model, let v = m.viewMode.smaller { m.setViewMode(v) } }
                .keyboardShortcut("-")
            Divider()
            Menu(L("Sort By")) {
                ForEach(SortKey.allCases) { key in
                    Button(key.title) { model?.setSort(key, ascending: true) }
                }
            }
            Menu(L("Group By")) {
                ForEach(GroupBy.allCases) { g in
                    Button(g.title) { model?.setGroupBy(g) }
                }
            }
            Divider()
            Button(model?.pane == .preview ? L("Hide Preview Pane") : L("Show Preview Pane")) { model?.togglePane(.preview) }
                .keyboardShortcut("p", modifiers: .option)
            Button(model?.pane == .details ? L("Hide Details Pane") : L("Show Details Pane")) { model?.togglePane(.details) }
                .keyboardShortcut("p", modifiers: [.option, .shift])
            Divider()
            Button(model?.showHidden == true ? L("Hide Hidden Items") : L("Show Hidden Items")) { model?.toggleHidden() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Button(model?.showExtensions == true ? L("Hide File Name Extensions") : L("Show File Name Extensions")) { model?.toggleExtensions() }
            Divider()
            Button(L("Refresh")) { model?.refresh() }
                .keyboardShortcut("r")
            Divider()
        }

        CommandMenu(L("Go")) {
            Button(L("Back")) { model?.goBack() }
                .keyboardShortcut("[")
                .disabled(!(model?.canGoBack ?? false))
            Button(L("Forward")) { model?.goForward() }
                .keyboardShortcut("]")
                .disabled(!(model?.canGoForward ?? false))
            Button(L("Up")) { model?.goUp() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(!(model?.canGoUp ?? false))
            Divider()
            Button(L("This Mac")) { model?.navigate(to: .thisMac) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button(L("Home")) { model?.navigate(to: AppModel.home) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button(L("Desktop")) { go(.desktopDirectory) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Button(L("Documents")) { go(.documentDirectory) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button(L("Downloads")) { go(.downloadsDirectory) }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button(L("Applications")) { model?.navigate(to: URL(fileURLWithPath: "/Applications")) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Divider()
            Button(L("Go to Folder… (Address Bar)")) { model?.addressEditing = true }
                .keyboardShortcut("l")
            Button(L("Go to Folder…")) { model?.addressEditing = true }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }
    }

    private func go(_ dir: FileManager.SearchPathDirectory) {
        if let u = FileManager.default.urls(for: dir, in: .userDomainMask).first { model?.navigate(to: u) }
    }
}
