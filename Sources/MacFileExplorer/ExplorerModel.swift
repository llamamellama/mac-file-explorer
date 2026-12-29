import AppKit
import CoreServices
import ExplorerCore
import Observation
import SwiftUI

enum SearchScope: String, CaseIterable, Identifiable {
    case thisMac, currentFolder
    var id: String { rawValue }
}

enum SearchMode: String, CaseIterable, Identifiable {
    case names, contents
    var id: String { rawValue }
    var title: String { self == .names ? L("File and folder names") : L("File contents (Spotlight)") }
}

/// The state of one explorer window (one tab).
@MainActor @Observable
final class ExplorerModel {
    // MARK: Navigation
    private(set) var location: Location { didSet { MenuRefresh.soon() } }
    private(set) var backStack: [Location] = []
    private(set) var forwardStack: [Location] = []

    // MARK: Contents
    private(set) var items: [FileItem] = []
    private(set) var listData: ListData = .empty
    private(set) var loadError: String?
    private(set) var isLoading = false
    var selectedRows = IndexSet() { didSet { if selectedRows != oldValue { MenuRefresh.soon() } } }

    // MARK: View
    var viewMode: ViewMode
    var sortKey: SortKey = .name
    var sortAscending = true
    /// The search can't run yet: the index is still being built.
    var searchWaitingForIndex = false
    var searchSortKey: SortKey = .relevance
    var searchSortAscending = true
    /// Search results under a header for each folder, like a tree.
    var groupResultsByFolder = UserDefaults.standard.bool(forKey: Pref.searchGroupByFolder) {
        didSet {
            UserDefaults.standard.set(groupResultsByFolder, forKey: Pref.searchGroupByFolder)
            if isSearching { applySearchSort() }
        }
    }
    var groupBy: GroupBy = .none
    var showHidden: Bool
    var showExtensions: Bool
    var pane: DetailPane = .none

    // MARK: Search
    var searchText = "" { didSet { if searchText.isEmpty != oldValue.isEmpty { MenuRefresh.soon() } } }
    var searchScope: SearchScope = .thisMac
    var searchMode: SearchMode = .names
    var searchOptions = SearchOptions()
    private(set) var searchSummary = ""
    private(set) var searchWarnings: [String] = []
    private(set) var isSearchRunning = false
    /// Search words to show in bold in result names.
    private(set) var highlightTerms: [String] = []
    private var relevanceResult: SearchResult?
    private var searchFlag: CancellationFlag?
    private var spotlight: SpotlightSearch?
    private var lastSearchIndexVersion = -1
    private var lastSearchTime = Date.distantPast

    // MARK: UI requests
    var addressEditing = false
    var focusSearchToken = 0
    var propertiesTarget: PropertiesTarget?
    var batchRenameTarget: BatchRenameTarget?
    /// The jump-to-folder finder, while it's open.
    var jumpPalette: JumpPaletteModel?
    /// What was picked in it, done once it has closed.
    @ObservationIgnored var pendingJump: JumpTarget?
    weak var window: NSWindow?
    weak var list: FileListController?

    private var watcher: FolderWatcher?
    private var loadGeneration = 0
    private var reloadScheduled = false
    private var folderSizesScheduled = false

    struct PropertiesTarget: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    init(start: Location? = nil) {
        Pref.register()
        let d = UserDefaults.standard
        location = start ?? AppModel.startLocation()
        viewMode = ViewMode(rawValue: d.string(forKey: Pref.defaultView) ?? "") ?? .details
        showHidden = d.bool(forKey: Pref.showHidden)
        showExtensions = d.bool(forKey: Pref.showExtensions)
        searchOptions.includeHidden = d.bool(forKey: Pref.searchIncludeHidden)
        searchOptions.includeSystem = d.bool(forKey: Pref.searchIncludeSystem)
        searchOptions.matchInsideWords = d.bool(forKey: Pref.searchInsideWords)
        load()
        AppModel.shared.register(self)
    }

    // MARK: - Derived state

    var isSearching: Bool { !trimmedSearch.isEmpty }
    var trimmedSearch: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    var currentFolder: URL? { location.url }
    /// The folder new items and pastes go into (not while searching).
    var targetFolder: URL? { isSearching ? nil : currentFolder }

    var title: String {
        if isSearching { return L("Search: %@", trimmedSearch) }
        return location.title
    }

    var selectedURLs: [URL] { listData.urls(selectedRows) }
    var selectedItems: [FileItem] { listData.items(selectedRows) }
    var singleSelection: FileItem? { selectedRows.count == 1 ? listData.item(selectedRows.first!) : nil }
    var canGoBack: Bool { !backStack.isEmpty || isSearching }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { location != .thisMac }

    var undoManager: UndoManager? { window?.undoManager }

    // MARK: - Navigation

    func navigate(to loc: Location, select: [URL] = []) {
        let leavingSearch = isSearching
        if leavingSearch { clearSearch(reload: false) }
        if loc == location {
            reload(select: select)
            return
        }
        backStack.append(location)
        if backStack.count > 100 { backStack.removeFirst() }
        forwardStack.removeAll()
        location = loc
        load(select: select)
    }

    func navigate(to url: URL, select: [URL] = []) {
        navigate(to: .folder(url.standardizedFileURL), select: select)
    }

    func goBack() {
        if isSearching {
            clearSearch()
            return
        }
        guard let prev = backStack.popLast() else { return }
        let from = location
        forwardStack.append(location)
        location = prev
        load(select: from.url.map { [$0] } ?? [])
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(location)
        location = next
        load()
    }

    /// Up one level, selecting the folder we came from (as Windows does).
    func goUp() {
        guard case let .folder(url) = location else { return }
        if url.path == "/" || url.pathComponents.count <= 1 {
            navigate(to: .thisMac)
        } else if url.path.hasPrefix("/Volumes/") && url.pathComponents.count == 3 {
            navigate(to: .thisMac)
        } else {
            navigate(to: url.deletingLastPathComponent(), select: [url])
        }
    }

    func refresh() {
        if isSearching { runSearch(force: true) } else { reload(select: selectedURLs) }
    }

    /// Reads the rows again from disk, keeping the list and the selection,
    /// as after tags change. A search keeps its results rather than asking
    /// Spotlight again before it has caught up.
    func refreshRows() {
        if isSearching {
            // Same results, same rows: keep the selected rows as they are.
            let rows = selectedRows
            listData = ListData(source: listData.source, sections: listData.sections)
            selectedRows = rows.filteredIndexSet { $0 < listData.count }
            list?.show(listData, selection: selectedRows)
        } else {
            reload(select: selectedURLs)
        }
    }

    /// Typed into the address bar. Accepts ~, ~/Downloads, absolute paths,
    /// "This Mac", and a path to a file (opens its folder and selects it).
    @discardableResult
    func go(toPath raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return false }
        if text.caseInsensitiveCompare("This Mac") == .orderedSame || text.caseInsensitiveCompare(L("This Mac")) == .orderedSame {
            navigate(to: .thisMac)
            return true
        }
        var path = SearchQuery.expandPath(text)
        if path.hasPrefix("file://"), let u = URL(string: path) { path = u.path }
        if !path.hasPrefix("/") {
            guard let base = currentFolder else { return false }
            path = base.appendingPathComponent(path).path
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return false }
        if isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path) {
            navigate(to: url)
        } else {
            navigate(to: url.deletingLastPathComponent(), select: [url])
        }
        return true
    }

    // MARK: - Loading

    private func load(select: [URL] = []) {
        watcher = nil
        selectedRows = []
        loadError = nil
        guard case let .folder(url) = location else {
            items = []
            setListData(.empty)
            return
        }
        isLoading = true
        loadGeneration += 1
        let generation = loadGeneration
        let hidden = showHidden
        Task.detached(priority: .userInitiated) {
            let result = Result { try FolderLoader.load(url, showHidden: hidden) }
            await MainActor.run {
                guard generation == self.loadGeneration else { return }
                self.isLoading = false
                switch result {
                case let .success(list):
                    self.items = list
                    self.loadError = nil
                case let .failure(error):
                    self.items = []
                    self.loadError = error.localizedDescription
                }
                if !self.isSearching { self.rebuildListData(select: select) }
                self.watcher = FolderWatcher(url: url) { [weak self] in self?.scheduleReload() }
                self.loadFolderSizes(url, generation: generation)
            }
        }
    }

    func reload(select: [URL]? = nil, rename: URL? = nil) {
        guard case let .folder(url) = location else { return }
        let keep = select ?? selectedURLs
        loadGeneration += 1
        let generation = loadGeneration
        let hidden = showHidden
        Task.detached(priority: .userInitiated) {
            let result = Result { try FolderLoader.load(url, showHidden: hidden) }
            await MainActor.run {
                guard generation == self.loadGeneration else { return }
                // A reload that overtook the folder's first load finishes
                // that load's work too, so the folder keeps updating.
                if self.isLoading {
                    self.isLoading = false
                    if self.watcher == nil { self.watcher = FolderWatcher(url: url) { [weak self] in self?.scheduleReload() } }
                }
                switch result {
                case let .success(list):
                    self.items = list
                    self.loadError = nil
                case let .failure(error):
                    self.items = []
                    self.loadError = error.localizedDescription
                }
                if !self.isSearching {
                    self.rebuildListData(select: keep)
                    if let rename, let row = self.listData.row(of: rename) { self.list?.beginRename(row: row) }
                }
                self.loadFolderSizes(url, generation: generation)
            }
        }
    }

    /// Fills in the sizes of the folders in this listing from the index,
    /// which already knows the size of every file. Folders the index doesn't
    /// cover (network drives, folders left out) keep a blank size.
    private func loadFolderSizes(_ url: URL, generation: Int) {
        guard items.contains(where: { $0.isFolder || $0.isPackage }),
              let index = AppModel.shared.indexService.index else { return }
        let path = FolderWatcher.canonical(url.path)
        Task.detached(priority: .utility) {
            let totals = index.folderTotals(inside: path)
            await MainActor.run {
                guard generation == self.loadGeneration, let totals else { return }
                var changed = false
                for k in self.items.indices where self.items[k].isFolder || self.items[k].isPackage {
                    guard let t = totals[self.items[k].name.precomposedStringWithCanonicalMapping] else { continue }
                    let size = Int64(clamping: t.bytes)
                    if self.items[k].size != size || self.items[k].sizeIsPartial == t.complete {
                        self.items[k].size = size
                        self.items[k].sizeIsPartial = !t.complete
                        changed = true
                    }
                }
                if changed, !self.isSearching, self.list?.isRenaming != true {
                    self.rebuildListData(select: self.selectedURLs)
                }
            }
        }
    }

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            if self.list?.isRenaming != true { self.reload() }
        }
    }

    /// Re-sorts and re-groups the folder listing.
    func rebuildListData(select: [URL] = []) {
        let data = ListData.folder(items, sort: sortKey == .relevance || sortKey == .folder ? .name : sortKey,
                                   ascending: sortAscending,
                                   foldersFirst: UserDefaults.standard.bool(forKey: Pref.foldersFirst),
                                   groupBy: groupBy)
        setListData(data, select: select)
    }

    private func setListData(_ data: ListData, select: [URL] = []) {
        listData = data
        selectedRows = IndexSet(select.compactMap { data.row(of: $0) })
        list?.show(data, selection: selectedRows)
    }

    // MARK: - Sorting and view

    func setSort(_ key: SortKey, ascending: Bool? = nil) {
        if isSearching {
            if searchSortKey == key, ascending == nil { searchSortAscending.toggle() } else {
                searchSortKey = key
                searchSortAscending = ascending ?? (key != .modified && key != .size)
            }
            applySearchSort()
        } else {
            if sortKey == key, ascending == nil { sortAscending.toggle() } else {
                sortKey = key
                sortAscending = ascending ?? true
            }
            rebuildListData(select: selectedURLs)
        }
    }

    var activeSortKey: SortKey { isSearching ? searchSortKey : sortKey }
    var activeSortAscending: Bool { isSearching ? searchSortAscending : sortAscending }

    func setGroupBy(_ g: GroupBy) {
        groupBy = g
        if !isSearching { rebuildListData(select: selectedURLs) }
    }

    func setViewMode(_ mode: ViewMode) {
        viewMode = mode
    }

    func toggleHidden() {
        showHidden.toggle()
        UserDefaults.standard.set(showHidden, forKey: Pref.showHidden)
        reload()
    }

    func toggleExtensions() {
        showExtensions.toggle()
        UserDefaults.standard.set(showExtensions, forKey: Pref.showExtensions)
        list?.refreshVisible()
    }

    func togglePane(_ p: DetailPane) {
        pane = pane == p ? .none : p
    }

    // MARK: - Opening

    func open(row: Int, inNewTab: Bool = false) {
        guard row >= 0 && row < listData.count else { return }
        open(listData.item(row), inNewTab: inNewTab)
    }

    func open(_ item: FileItem, inNewTab: Bool = false) {
        if isSearching { AppModel.shared.noteRecentSearch(trimmedSearch) }
        var target = item.url
        if item.isAlias, let resolved = try? URL(resolvingAliasFileAt: item.url) { target = resolved }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir)
        if !exists {
            showAlert(L("“%@” can't be found. It may have been moved or deleted.", FileItem.visible(item.name)))
            return
        }
        if isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: target.path) {
            if inNewTab { TabCoordinator.openTab(path: target.path, from: window) } else { navigate(to: target) }
        } else {
            guard confirmRunning(target) else { return }
            NSWorkspace.shared.open(target)
        }
    }

    /// Before opening an app, program or installer that Gatekeeper won't
    /// check (it wasn't downloaded, so it has no quarantine mark) and that
    /// isn't in an Applications folder, say what it really is and ask.
    /// Files from USB drives, network shares and archives often look like
    /// documents but aren't.
    func confirmRunning(_ link: URL) -> Bool {
        let url = link.resolvingSymlinksInPath()  // what opens
        guard FileItem.runsCode(url) else { return true }
        let path = url.resolvingSymlinksInPath().path
        let trusted = ["/Applications/", "/System/Applications/", "/System/Library/CoreServices/",
                       AppModel.home.path + "/Applications/"]
        if trusted.contains(where: { path.hasPrefix($0) }) { return true }
        let quarantined = (try? url.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties != nil
        if quarantined { return true }  // Gatekeeper will check it
        let kind = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription ?? L("Program")
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = L("“%@” is a program, not a document.", FileItem.visible(url.lastPathComponent))
        a.informativeText = L("Kind: %@\nIn: %@\n\nOpening it runs it. macOS won't check it first, because it wasn't downloaded. Open it only if you trust where it came from.",
                              kind, (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
        let open = a.addButton(withTitle: L("Open"))
        let cancel = a.addButton(withTitle: L("Cancel"))
        open.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        return a.runModal() == .alertFirstButtonReturn
    }

    func openSelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        if items.count > 15 {
            let a = NSAlert()
            a.messageText = Lp("Open %@ item at once?", "Open %@ items at once?", items.count, Format.count(items.count))
            a.informativeText = L("Each file opens in its app, and each folder in a new tab.")
            a.addButton(withTitle: L("Open All"))
            a.addButton(withTitle: L("Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        let folders = items.filter(\.isFolder)
        let files = items.filter { !$0.isFolder }
        for f in files { open(f) }
        if let first = folders.first {
            for extra in folders.dropFirst() { TabCoordinator.openTab(path: extra.url.path, from: window) }
            open(first)
        }
    }

    /// For search results: open the folder that holds the item and select it.
    func openFileLocation() {
        guard let item = singleSelection ?? selectedItems.first else { return }
        navigate(to: item.parent, select: [item.url])
    }

    // MARK: - Search

    func focusSearch() { focusSearchToken += 1 }

    // MARK: - Jump-to-folder finder

    func showJumpPalette() {
        guard jumpPalette == nil else { return }
        // Read the menus now, while this window is in front, so the finder
        // shows which commands work here.
        jumpPalette = JumpPaletteModel(recent: backStack.reversed().compactMap(\.url).filter { $0 != currentFolder })
    }

    /// Runs what was picked once the finder has closed, so a command that
    /// opens its own window or asks a question can.
    func runPendingJump() {
        guard let target = pendingJump else { return }
        pendingJump = nil
        switch target {
        case let .folder(url):
            navigate(to: url)
        case let .command(c):
            // Let the menus catch up with this window being in front again.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                MainActor.assumeIsolated {
                    if !MenuCommands.run(c) { NSSound.beep() }
                }
            }
        }
    }

    func clearSearch(reload: Bool = true) {
        searchFlag?.cancel()
        spotlight?.stop()
        spotlight = nil
        searchText = ""
        highlightTerms = []
        relevanceResult = nil
        searchSummary = ""
        searchWaitingForIndex = false
        searchWarnings = []
        isSearchRunning = false
        if reload { rebuildListData() }
    }

    var searchScopePath: String? {
        guard searchScope == .currentFolder, let url = currentFolder else { return nil }
        return url.path
    }

    var searchPlaceholder: String {
        if searchScope == .currentFolder, location != .thisMac { return L("Search %@", location.title) }
        return L("Search This Mac")
    }

    /// Runs the search for the current text. Called as the user types.
    func runSearch(force: Bool = false) {
        searchFlag?.cancel()
        spotlight?.stop()
        let text = trimmedSearch
        guard !text.isEmpty else {
            if relevanceResult != nil || listData.isSearch { clearSearch() }
            return
        }
        lastSearchTime = Date()
        lastSearchIndexVersion = AppModel.shared.indexVersion
        // A search left in place for a moment goes into Recent Searches.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.trimmedSearch == text, self.listData.count > 0 else { return }
            AppModel.shared.noteRecentSearch(text)
        }
        highlightTerms = SearchQuery.parse(text).highlightTerms

        if searchMode == .contents {
            runSpotlight(text)
            return
        }
        let service = AppModel.shared.indexService
        guard service.index != nil else {
            searchSummary = L("The index is still being built. Results appear when it's ready.")
            searchWaitingForIndex = true
            relevanceResult = nil
            setListData(ListData(source: .urls([])))
            return
        }
        searchWaitingForIndex = false
        var opts = searchOptions
        opts.scopePath = searchScopePath
        let flag = CancellationFlag()
        searchFlag = flag
        isSearchRunning = true
        let sortKey = searchSortKey, ascending = searchSortAscending, grouped = groupResultsByFolder
        DispatchQueue.global(qos: .userInitiated).async {
            guard let result = service.search(text, options: opts, cancel: flag) else { return }
            let display = sortKey == .relevance && ascending ? result : result.sorted(by: sortKey.resultSortKey, ascending: ascending)
            let grouping = grouped ? display.groupedByFolder() : nil
            DispatchQueue.main.async {
                guard !flag.isCancelled else { return }
                self.isSearchRunning = false
                self.relevanceResult = result
                self.searchWarnings = result.warnings.map(\.localized)
                self.searchSummary = ExplorerModel.summary(result, grouped: grouped)
                self.setListData(ExplorerModel.searchListData(display, grouping: grouping))
            }
        }
    }

    private func applySearchSort() {
        guard let base = relevanceResult else {
            if case let .urls(urls) = listData.source { sortURLResults(urls) }
            return
        }
        let key = searchSortKey, ascending = searchSortAscending, grouped = groupResultsByFolder
        isSearchRunning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let sorted = base.sorted(by: key.resultSortKey, ascending: ascending, relevanceOrder: base.items)
            let grouping = grouped ? sorted.groupedByFolder() : nil
            DispatchQueue.main.async {
                self.isSearchRunning = false
                guard self.relevanceResult === base else { return }
                self.searchSummary = ExplorerModel.summary(base, grouped: grouped)
                self.setListData(ExplorerModel.searchListData(sorted, grouping: grouping))
            }
        }
    }

    /// The list for index results: flat, or under a header for each folder
    /// when `grouping` (worked out off the main thread) is there.
    static func searchListData(_ result: SearchResult,
                               grouping: (result: SearchResult, folders: [(path: String, range: Range<Int>)])?) -> ListData {
        guard let g = grouping else { return ListData(source: .index(result)) }
        let sections = g.folders.map { f in
            ListData.Section(title: FileItem.visible((f.path as NSString).abbreviatingWithTildeInPath),
                             range: f.range, path: f.path)
        }
        return ListData(source: .index(g.result), sections: sections)
    }

    nonisolated static func summary(_ result: SearchResult, grouped: Bool) -> String {
        var s = Lp("%@ result in %@ s", "%@ results in %@ s", result.count, Format.count(result.count), Format.seconds(result.elapsed, digits: 2))
        if grouped && result.count > SearchResult.groupingLimit {
            s += " · " + L("not grouped by folder past %@", Format.count(SearchResult.groupingLimit))
        }
        return s
    }

    private func sortURLResults(_ urls: [URL]) {
        let items = urls.map { FileItem(url: $0) }
        let key = searchSortKey == .relevance ? SortKey.name : searchSortKey
        let sorted = items.sorted {
            let r = ListData.compare($0, $1, by: key)
            return searchSortAscending ? r == .orderedAscending : r == .orderedDescending
        }
        setListData(ListData(source: .urls(sorted.map(\.url))))
    }

    private func runSpotlight(_ text: String) {
        isSearchRunning = true
        relevanceResult = nil
        let scope = searchScope == .currentFolder ? currentFolder : nil
        spotlight = SpotlightSearch(text: text, scope: scope) { [weak self] urls, elapsed in
            guard let self, self.trimmedSearch == text else { return }
            self.isSearchRunning = false
            self.searchWarnings = []
            self.searchSummary = Lp("%@ Spotlight result in %@ s", "%@ Spotlight results in %@ s", urls.count, Format.count(urls.count), Format.seconds(elapsed, digits: 1))
            self.setListData(ListData(source: .urls(urls)))
        }
    }

    /// Re-runs a name search when the index changed, unless the user is in
    /// the middle of something.
    func indexDidChange(version: Int) {
        // In a folder, files deep inside may have changed its folders' sizes.
        if !isSearching, case .folder = location, !folderSizesScheduled {
            folderSizesScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.folderSizesScheduled = false
                if case let .folder(url) = self.location { self.loadFolderSizes(url, generation: self.loadGeneration) }
            }
        }
        guard isSearching, searchMode == .names, version != lastSearchIndexVersion else { return }
        let indexWasMissing = relevanceResult == nil
        guard indexWasMissing || (selectedRows.isEmpty && list?.isRenaming != true
                                  && Date().timeIntervalSince(lastSearchTime) > 3) else { return }
        runSearch()
    }

    func insertSearchFilter(_ filter: String) {
        var t = searchText
        if !t.isEmpty && !t.hasSuffix(" ") { t += " " }
        searchText = t + filter + " "
        focusSearch()
    }

    // MARK: - Messages

    // MARK: - Recent and saved searches

    /// Runs a search from Recent Searches or the sidebar.
    func useSearch(_ query: String) {
        searchScope = .thisMac
        searchText = query
        runSearch(force: true)
        focusSearch()
    }

    /// Asks for a name and keeps the current search in the sidebar. A search
    /// limited to the current folder keeps that folder as an in: filter.
    func promptSaveSearch() {
        var query = trimmedSearch
        guard !query.isEmpty else { return }
        if searchScope == .currentFolder, let folder = currentFolder, !query.lowercased().contains("in:") {
            query = "in:" + SearchQuery.quoted(folder.path) + " " + query
        }
        let alert = NSAlert()
        alert.messageText = L("Save this search")
        alert.informativeText = L("It appears under Saved Searches in the sidebar.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = trimmedSearch
        field.placeholderString = L("Name")
        alert.accessoryView = field
        alert.addButton(withTitle: L("Save"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        let save = { (response: NSApplication.ModalResponse) in
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            AppModel.shared.saveSearch(name: name.isEmpty ? query : String(name.prefix(100)), query: query)
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: save) } else { save(alert.runModal()) }
    }

    func showAlert(_ message: String, info: String? = nil) {
        let alert = NSAlert()
        alert.messageText = message
        if let info { alert.informativeText = info }
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

// MARK: - Folder watching

/// Calls back when a folder's entries change (added, removed, renamed).
/// Watches the open folder. The vnode source reports added, removed and
/// renamed entries at once. FSEvents also reports files that change in place,
/// such as a growing download or a saved document, which the vnode source
/// doesn't see, and folders inside this one whose dates change.
final class FolderWatcher {
    private var source: DispatchSourceFileSystemObject?
    private let events: FSEventsWatcher

    init?(url: URL, onChange: @escaping @MainActor () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link],
                                                          queue: .main)
        s.setEventHandler { MainActor.assumeIsolated { onChange() } }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s

        let folder = Self.canonical(url.path)
        let notify: @Sendable () -> Void = { DispatchQueue.main.async { MainActor.assumeIsolated { onChange() } } }
        events = FSEventsWatcher { changes in
            let relevant = changes.contains { c in
                if c.mustScanSubdirectories || c.eventsWereDropped
                    || c.flags & UInt32(kFSEventStreamEventFlagRootChanged) != 0 { return true }
                let p = Self.canonical(c.path)
                return p == folder || (p as NSString).deletingLastPathComponent == folder
            }
            if relevant { notify() }
        }
        events.start(paths: [folder], since: nil, latency: 0.5)
    }

    deinit {
        source?.cancel()
        events.stop()
    }

    /// The real path, as FSEvents reports it, without a trailing slash or the
    /// data volume's prefix.
    static func canonical(_ path: String) -> String {
        var p = path
        if let r = realpath(path, nil) {
            p = String(cString: r)
            free(r)
        }
        let data = "/System/Volumes/Data"
        if p.hasPrefix(data + "/") { p = String(p.dropFirst(data.count)) }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

// MARK: - Spotlight

/// File-content search through Spotlight.
@MainActor
final class SpotlightSearch: NSObject {
    private let query = NSMetadataQuery()
    private let completion: ([URL], TimeInterval) -> Void
    private let start = Date()
    private var observer: NSObjectProtocol?

    init(text: String, scope: URL?, completion: @escaping ([URL], TimeInterval) -> Void) {
        self.completion = completion
        super.init()
        query.predicate = NSPredicate(format: "(kMDItemTextContent CONTAINS[cd] %@) OR (kMDItemFSName CONTAINS[cd] %@)", text, text)
        query.searchScopes = scope.map { [$0] } ?? [NSMetadataQueryLocalComputerScope]
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        query.start()
    }

    private func finish() {
        query.disableUpdates()
        query.stop()
        var urls: [URL] = []
        let n = min(query.resultCount, 20_000)
        for i in 0..<n {
            if let item = query.result(at: i) as? NSMetadataItem, let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                urls.append(URL(fileURLWithPath: path))
            }
        }
        completion(urls, Date().timeIntervalSince(start))
    }

    func stop() {
        query.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}
