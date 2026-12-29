import AppKit
import ExplorerCore
import Quartz
import SwiftUI

/// The whole window: sidebar, address row, command bar, list, panes, status bar.
struct ExplorerView: View {
    @Bindable var model: ExplorerModel
    private var app: AppModel { AppModel.shared }
    @ViewState private var showSearchTips = false

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 170, ideal: 220, max: 380)
        } detail: {
            VStack(spacing: 0) {
                AddressRow(model: model, showSearchTips: $showSearchTips)
                Divider()
                CommandBar(model: model)
                Divider()
                AccessReminder()
                HSplitView {
                    mainContent
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    if model.pane != .none {
                        PaneView(model: model)
                            .frame(minWidth: 220, idealWidth: 300, maxWidth: 560, maxHeight: .infinity)
                    }
                }
                Divider()
                StatusBar(model: model)
            }
        }
        .sheet(item: $model.batchRenameTarget) { target in
            BatchRenameView(target: target, model: model)
        }
        .sheet(item: $model.jumpPalette, onDismiss: { model.runPendingJump() }) { palette in
            JumpPaletteView(palette: palette,
                            onPick: { target in
                                model.pendingJump = target
                                model.jumpPalette = nil
                            },
                            onClose: { model.jumpPalette = nil })
        }
        .sheet(item: $model.propertiesTarget) { target in
            PropertiesView(urls: target.urls)
        }
        .sheet(isPresented: $showSearchTips) {
            SearchTipsView()
        }
        .onChange(of: app.indexVersion) { _, version in
            model.indexDidChange(version: version)
        }
        .onReceive(NotificationCenter.default.publisher(for: .explorerListPrefsChanged)) { _ in
            if !model.isSearching { model.rebuildListData(select: model.selectedURLs) }
        }
    }

    @ViewBuilder private var mainContent: some View {
        if model.location == .thisMac && !model.isSearching {
            ThisMacView(model: model)
        } else {
            FileListView(model: model, mode: model.viewMode, showExtensions: model.showExtensions,
                         cutCount: app.cutURLs.count)
        }
    }
}

/// Hosts the AppKit list controller.
struct FileListView: NSViewRepresentable {
    let model: ExplorerModel
    let mode: ViewMode
    let showExtensions: Bool
    let cutCount: Int

    func makeCoordinator() -> FileListController { FileListController() }

    func makeNSView(context: Context) -> NSView {
        let c = context.coordinator
        c.model = model
        model.list = c
        c.sync(mode: mode, showExtensions: showExtensions)
        c.show(model.listData, selection: model.selectedRows)
        DispatchQueue.main.async { c.focus() }
        return c.container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let c = context.coordinator
        if model.list !== c {
            model.list = c
            c.show(model.listData, selection: model.selectedRows)
        }
        c.sync(mode: mode, showExtensions: showExtensions)
    }
}

// MARK: - Address row

struct AddressRow: View {
    @Bindable var model: ExplorerModel
    @Binding var showSearchTips: Bool

    var body: some View {
        HStack(spacing: 4) {
            NavButton(symbol: "arrow.left", help: L("Back (⌘[)"), disabled: !model.canGoBack) { model.goBack() }
            NavButton(symbol: "arrow.right", help: L("Forward (⌘])"), disabled: !model.canGoForward) { model.goForward() }
            NavButton(symbol: "arrow.up", help: L("Up to the parent folder (⌘↑)"), disabled: !model.canGoUp) { model.goUp() }
            NavButton(symbol: "arrow.clockwise", help: L("Refresh (⌘R)"), disabled: false) { model.refresh() }
            AddressBar(model: model)
                .frame(minWidth: 200, maxWidth: .infinity)
            SearchBox(model: model, showSearchTips: $showSearchTips)
                .frame(minWidth: 200, idealWidth: 320, maxWidth: 380)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

struct NavButton: View {
    let symbol: String
    let help: String
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .help(help)
    }
}

struct FieldBackground: ViewModifier {
    var focused = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(focused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: focused ? 2 : 1))
    }
}

/// Breadcrumbs, or a text field when editing (click empty space or Cmd+L).
struct AddressBar: View {
    @Bindable var model: ExplorerModel
    @ViewState private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if model.addressEditing {
                HStack(spacing: 6) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    TextField(L("Type a path, such as ~/Downloads or /Applications"), text: $text)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .onSubmit {
                            if model.go(toPath: text) { model.addressEditing = false } else { NSSound.beep() }
                        }
                        .onExitCommand { model.addressEditing = false }
                }
                .onAppear {
                    text = model.currentFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? L("This Mac")
                    DispatchQueue.main.async { focused = true }
                }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { model.addressEditing = false }
                }
            } else {
                Breadcrumbs(model: model)
            }
        }
        .modifier(FieldBackground(focused: model.addressEditing))
    }
}

struct Crumb: Identifiable {
    let id: Int
    let title: String
    let location: Location?
    let symbol: String?
}

struct Breadcrumbs: View {
    let model: ExplorerModel

    var crumbs: [Crumb] {
        var list = [Crumb(id: 0, title: L("This Mac"), location: .thisMac, symbol: "desktopcomputer")]
        if case let .folder(url) = model.location {
            let comps = url.standardizedFileURL.pathComponents
            var start = 1
            var path = "/"
            if comps.count >= 3 && comps[1] == "Volumes" {
                path = "/Volumes/" + comps[2]
                start = 3
                list.append(Crumb(id: 1, title: comps[2], location: .folder(URL(fileURLWithPath: path)), symbol: "externaldrive"))
            } else {
                list.append(Crumb(id: 1, title: FileItem.displayName(URL(fileURLWithPath: "/")), location: .folder(URL(fileURLWithPath: "/")), symbol: "internaldrive"))
            }
            for (k, c) in comps.enumerated() where k >= start {
                path = (path as NSString).appendingPathComponent(c)
                let u = URL(fileURLWithPath: path)
                list.append(Crumb(id: list.count, title: FileItem.visible(FileManager.default.displayName(atPath: u.path)), location: .folder(u), symbol: nil))
            }
        }
        if model.isSearching {
            list.append(Crumb(id: list.count, title: L("Search results"), location: nil, symbol: "magnifyingglass"))
        }
        return list
    }

    var body: some View {
        let all = crumbs
        HStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                ForEach(0..<all.count, id: \.self) { hidden in
                    row(all, hiding: hidden)
                }
            }
            .layoutPriority(1)
            Color.clear
                .contentShape(Rectangle())
                .frame(minWidth: 20, maxWidth: .infinity)
                .onTapGesture { model.addressEditing = true }
        }
    }

    /// Hides the first `hiding` crumbs behind a « menu, as Windows does.
    private func row(_ all: [Crumb], hiding: Int) -> some View {
        HStack(spacing: 0) {
            if hiding > 0 {
                Menu {
                    ForEach(all.prefix(hiding).reversed()) { c in
                        Button(c.title) { if let l = c.location { model.navigate(to: l) } }
                    }
                } label: {
                    Text("«")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.horizontal, 4)
            }
            ForEach(all.dropFirst(hiding)) { c in
                Button {
                    if let l = c.location { model.navigate(to: l) }
                } label: {
                    HStack(spacing: 4) {
                        if let s = c.symbol { Image(systemName: s).foregroundStyle(.secondary) }
                        Text(c.title).lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CrumbStyle())
                .fixedSize()
                if c.location != nil {
                    Button {
                        SubfolderMenu.show(for: c.location!, model: model)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CrumbStyle())
                    .help(L("Show the folders inside"))
                }
            }
        }
        .fixedSize()
    }
}

struct CrumbStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 4)
                .fill(configuration.isPressed ? Color.accentColor.opacity(0.25) : Color.clear))
    }
}

/// The menu behind each breadcrumb chevron.
@MainActor
enum SubfolderMenu {
    static func show(for location: Location, model: ExplorerModel) {
        let menu = NSMenu()
        func add(_ url: URL, title: String? = nil, current: Bool = false) {
            let item = ActionMenuItem(title ?? FileItem.displayName(url)) { model.navigate(to: url) }
            let icon = IconCache.pathIcon(url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.state = current ? .on : .off
            menu.addItem(item)
        }
        let currentPath = model.currentFolder?.path ?? ""
        switch location {
        case .thisMac:
            for f in [AppModel.home] + AppModel.standardFolders { add(f) }
            add(URL(fileURLWithPath: "/Applications"))
            menu.addItem(.separator())
            for v in AppModel.shared.volumes { add(v) }
        case let .folder(url):
            let subs = FolderLoader.subfolders(of: url, showHidden: model.showHidden)
            if subs.isEmpty {
                let none = NSMenuItem(title: L("No folders inside"), action: nil, keyEquivalent: "")
                none.isEnabled = false
                menu.addItem(none)
            }
            for s in subs.prefix(400) {
                add(s, current: currentPath == s.path || currentPath.hasPrefix(s.path + "/"))
            }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

// MARK: - Search box

struct SearchBox: View {
    static var dateChoices: [(String, String)] {
        [(L("Today"), "today"), (L("Yesterday"), "yesterday"), (L("This week"), "thisweek"),
         (L("Last week"), "lastweek"), (L("This month"), "thismonth"), (L("Last month"), "lastmonth"),
         (L("This year"), "thisyear"), (L("Last year"), "lastyear"), (L("Last 7 days"), "7d"),
         (L("Last 30 days"), "30d")]
    }

    @Bindable var model: ExplorerModel
    @Binding var showSearchTips: Bool
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(model.searchPlaceholder, text: $model.searchText)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { model.runSearch(force: true) }
                .onExitCommand {
                    model.clearSearch()
                    model.list?.focus()
                }
            if model.isSearchRunning {
                ProgressView().controlSize(.small)
            }
            if !model.searchText.isEmpty {
                Button {
                    model.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("Clear the search (Esc)"))
            }
            SearchOptionsMenu(model: model, showSearchTips: $showSearchTips)
        }
        .modifier(FieldBackground(focused: focused))
        .task(id: model.searchText) {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            model.runSearch()
        }
        .onChange(of: model.focusSearchToken) { focused = true }
        .onChange(of: model.searchScope) { model.runSearch() }
        .onChange(of: model.searchMode) { model.runSearch() }
        .onChange(of: model.searchOptions) { _, opts in
            UserDefaults.standard.set(opts.includeHidden, forKey: Pref.searchIncludeHidden)
            UserDefaults.standard.set(opts.includeSystem, forKey: Pref.searchIncludeSystem)
            UserDefaults.standard.set(opts.matchInsideWords, forKey: Pref.searchInsideWords)
            model.runSearch()
        }
    }
}

struct SearchOptionsMenu: View {
    @Bindable var model: ExplorerModel
    @Binding var showSearchTips: Bool

    var body: some View {
        Menu {
            Picker(L("Search in"), selection: $model.searchScope) {
                Text(L("This Mac (every file)")).tag(SearchScope.thisMac)
                Text(L("Current folder and subfolders")).tag(SearchScope.currentFolder)
            }
            .pickerStyle(.inline)
            Picker(L("Look at"), selection: $model.searchMode) {
                ForEach(SearchMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle(L("Match Case"), isOn: $model.searchOptions.matchCase)
            Toggle(L("Match Inside Words"), isOn: $model.searchOptions.matchInsideWords)
            Toggle(L("Match Full Path"), isOn: $model.searchOptions.matchPath)
            Toggle(L("Include Hidden Files"), isOn: $model.searchOptions.includeHidden)
            Toggle(L("Include System and Library Files"), isOn: $model.searchOptions.includeSystem)
            Divider()
            Menu(L("Kind")) {
                ForEach(KindFilter.allCases, id: \.self) { k in
                    Button(k.title) { model.insertSearchFilter("kind:\(k.rawValue)") }
                }
            }
            Menu(L("Date Modified")) {
                ForEach(SearchBox.dateChoices, id: \.1) { title, value in
                    Button(title) { model.insertSearchFilter("dm:\(value)") }
                }
            }
            Menu(L("Date Created")) {
                ForEach(SearchBox.dateChoices, id: \.1) { title, value in
                    Button(title) { model.insertSearchFilter("dc:\(value)") }
                }
            }
            Menu(L("Tag")) {
                ForEach(TagUI.choices(for: [])) { tag in
                    Button {
                        model.searchMode = .names
                        model.insertSearchFilter(SidebarTags.query(for: tag.name))
                    } label: {
                        Label { Text(tag.name) } icon: { Image(nsImage: TagUI.swatch(tag)) }
                    }
                }
            }
            Menu(L("Size")) {
                ForEach([(L("Empty (0 KB)"), "empty"), (L("Tiny (0 – 10 KB)"), "tiny"), (L("Small (10 – 100 KB)"), "small"),
                         (L("Medium (100 KB – 1 MB)"), "medium"), (L("Large (1 – 16 MB)"), "large"),
                         (L("Huge (16 – 128 MB)"), "huge"), (L("Gigantic (> 128 MB)"), "gigantic"),
                         (L("Over 1 GB"), ">1gb")], id: \.1) { title, value in
                    Button(title) { model.insertSearchFilter("size:\(value)") }
                }
            }
            Divider()
            Menu(L("Recent Searches")) {
                ForEach(AppModel.shared.recentSearches, id: \.self) { q in
                    Button(q) { model.useSearch(q) }
                }
                Divider()
                Button(L("Clear Recent Searches")) { AppModel.shared.clearRecentSearches() }
            }
            .disabled(AppModel.shared.recentSearches.isEmpty)
            Button(L("Save Search…")) { model.promptSaveSearch() }
                .disabled(!model.isSearching)
            Divider()
            Button(L("Search Tips…")) { showSearchTips = true }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Search options and filters"))
    }
}

// MARK: - Command bar

struct CommandBar: View {
    let model: ExplorerModel
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let count = model.selectedRows.count
        let canEdit = count > 0
        HStack(spacing: 2) {
            Menu {
                Button(L("Folder")) { FileActions.newFolder(in: model) }
                Button(L("Text Document")) { FileActions.newTextDocument(in: model) }
            } label: {
                Label(L("New"), systemImage: "plus.circle.fill")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.targetFolder == nil)
            .help(L("New folder (⇧⌘N) or text document"))

            Divider().frame(height: 18).padding(.horizontal, 4)

            BarButton(symbol: "scissors", help: L("Cut (⌘X)"), disabled: !canEdit) { FileActions.cut(model) }
            BarButton(symbol: "doc.on.doc", help: L("Copy (⌘C)"), disabled: !canEdit) { FileActions.copy(model) }
            BarButton(symbol: "doc.on.clipboard", help: L("Paste (⌘V)"), disabled: model.targetFolder == nil) { FileActions.paste(model: model) }
            BarButton(symbol: "character.cursor.ibeam", help: L("Rename (F2)"), disabled: count != 1) { model.list?.beginRenameSelection() }
            if canEdit && count <= 500 {
                ShareLink(items: model.selectedURLs) {
                    Image(systemName: "square.and.arrow.up").frame(width: 26, height: 24)
                }
                .buttonStyle(.borderless)
                .help(L("Share"))
            } else {
                BarButton(symbol: "square.and.arrow.up", help: L("Share"), disabled: true) {}
            }
            BarButton(symbol: "trash", help: L("Move to Trash (Delete)"), disabled: !canEdit) {
                FileActions.trash(model.selectedURLs, model: model)
            }

            Divider().frame(height: 18).padding(.horizontal, 4)

            Menu {
                let keys: [SortKey] = model.isSearching ? [.relevance, .name, .folder, .modified, .kind, .size]
                                                        : [.name, .modified, .kind, .size, .created, .ext]
                ForEach(keys) { k in
                    Button {
                        model.setSort(k, ascending: model.activeSortKey == k ? model.activeSortAscending : nil)
                    } label: {
                        if model.activeSortKey == k { Label(k.title, systemImage: "checkmark") } else { Text(k.title) }
                    }
                }
                Divider()
                Button { model.setSort(model.activeSortKey, ascending: true) } label: {
                    if model.activeSortAscending { Label(L("Ascending"), systemImage: "checkmark") } else { Text(L("Ascending")) }
                }
                Button { model.setSort(model.activeSortKey, ascending: false) } label: {
                    if !model.activeSortAscending { Label(L("Descending"), systemImage: "checkmark") } else { Text(L("Descending")) }
                }
                if model.isSearching {
                    Divider()
                    Toggle(L("Group by Folder"), isOn: Binding(get: { model.groupResultsByFolder },
                                                            set: { model.groupResultsByFolder = $0 }))
                } else {
                    Divider()
                    Menu(L("Group By")) {
                        ForEach(GroupBy.allCases) { g in
                            Button { model.setGroupBy(g) } label: {
                                if model.groupBy == g { Label(g.title, systemImage: "checkmark") } else { Text(g.title) }
                            }
                        }
                    }
                }
            } label: {
                Label(L("Sort"), systemImage: "arrow.up.arrow.down")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Menu {
                ForEach(ViewMode.allCases) { v in
                    Button { model.setViewMode(v) } label: {
                        Label(v.title, systemImage: model.viewMode == v ? "checkmark" : v.symbol)
                    }
                    .keyboardShortcut(KeyEquivalent(v.shortcut), modifiers: .command)
                }
                Divider()
                Toggle(L("Preview Pane"), isOn: Binding(get: { model.pane == .preview }, set: { _ in model.togglePane(.preview) }))
                Toggle(L("Details Pane"), isOn: Binding(get: { model.pane == .details }, set: { _ in model.togglePane(.details) }))
                Divider()
                Toggle(L("File Name Extensions"), isOn: Binding(get: { model.showExtensions }, set: { _ in model.toggleExtensions() }))
                Toggle(L("Hidden Items"), isOn: Binding(get: { model.showHidden }, set: { _ in model.toggleHidden() }))
            } label: {
                Label(L("View"), systemImage: model.viewMode.symbol)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Menu {
                Button(L("Undo")) { model.undoManager?.undo() }.disabled(!(model.undoManager?.canUndo ?? false))
                Divider()
                Button(L("Select All")) { model.list?.selectAll() }
                Button(L("Select None")) { model.list?.select(items: []) }
                Button(L("Invert Selection")) { model.list?.invertSelection() }
                Divider()
                Button(L("Copy as Path")) { FileActions.copyPaths(model.selectedURLs) }.disabled(!canEdit)
                Button(L("Compress to ZIP File")) { FileActions.compress(model.selectedURLs, model: model) }.disabled(!canEdit)
                Button(L("Create Shortcut (Alias)")) { FileActions.makeAlias(model.selectedURLs, model: model) }.disabled(!canEdit)
                if let folder = model.targetFolder {
                    Button(L("Open in Terminal")) { FileActions.openInTerminal(folder) }
                    Button(app.isPinned(folder) ? L("Unpin Folder from Quick Access") : L("Pin Folder to Quick Access")) {
                        if app.isPinned(folder) { app.unpin(folder) } else { app.pin(folder) }
                    }
                }
                Divider()
                Button(L("Properties")) {
                    let urls = model.selectedURLs.isEmpty ? (model.currentFolder.map { [$0] } ?? []) : model.selectedURLs
                    if !urls.isEmpty { model.propertiesTarget = .init(urls: urls) }
                }
                SettingsLink { Text(L("Options…")) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("More"))

            Spacer()

            BarButton(symbol: "info.circle", help: L("Details pane (⌥⇧P)"), disabled: false, on: model.pane == .details) {
                model.togglePane(.details)
            }
            BarButton(symbol: "eye", help: L("Preview pane (⌥P)"), disabled: false, on: model.pane == .preview) {
                model.togglePane(.preview)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
    }
}

struct BarButton: View {
    let symbol: String
    let help: String
    let disabled: Bool
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? Color.accentColor.opacity(0.2) : .clear))
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .help(help)
    }
}

// MARK: - Status bar

struct StatusBar: View {
    let model: ExplorerModel
    private var app: AppModel { AppModel.shared }

    var body: some View {
        HStack(spacing: 14) {
            if model.location == .thisMac && !model.isSearching {
                Text(Lp("%@ drive", "%@ drives", app.volumes.count, Format.count(app.volumes.count)))
            } else {
                Text(model.isSearching ? Lp("%@ result", "%@ results", model.listData.count, Format.count(model.listData.count))
                     : Format.items(model.listData.count))
            }
            let n = model.selectedRows.count
            if n > 0 {
                let size = model.listData.totalSize(model.selectedRows)
                Text(Lp("%@ item selected", "%@ items selected", n, Format.count(n)) + (size > 0 ? "  \(Format.size(size))" : ""))
            }
            if model.isSearching {
                Text(model.searchSummary).foregroundStyle(.secondary)
                ForEach(model.searchWarnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            Spacer()
            ForEach(app.operations.jobs) { job in
                HStack(spacing: 6) {
                    ProgressView(value: job.fraction).frame(width: 90)
                    Text(job.detail.isEmpty ? job.title : "\(job.title) · \(job.detail)")
                        .lineLimit(1).truncationMode(.head).frame(maxWidth: 460)
                        .help(job.detail.isEmpty ? job.title : "\(job.title)\n\(job.detail)")
                    Button { app.operations.cancel(job) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .help(L("Stop"))
                }
                .id("\(job.id)-\(app.operations.tick)")
            }
            IndexStatusView()
            HStack(spacing: 0) {
                BarButton(symbol: "list.bullet", help: L("Details (⌘6)"), disabled: false, on: model.viewMode == .details) {
                    model.setViewMode(.details)
                }
                BarButton(symbol: "square.grid.2x2", help: L("Large icons (⌘2)"), disabled: false, on: model.viewMode == .large) {
                    model.setViewMode(.large)
                }
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 26)
    }
}

struct IndexStatusView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let s = app.indexStatus
        SettingsLink {
            HStack(spacing: 5) {
                switch s.phase {
                case .starting, .loading:
                    ProgressView().controlSize(.mini)
                    Text(L("Loading index…"))
                case let .scanning(n):
                    ProgressView().controlSize(.mini)
                    Text(Lp("Indexing… %@ item", "Indexing… %@ items", n, Format.count(n)))
                case .ready where s.isAddingProtectedFolders:
                    ProgressView().controlSize(.mini)
                    Text(L("Adding Desktop, Documents and Downloads…"))
                case .ready:
                    Image(systemName: s.isRebuildingInBackground ? "arrow.triangle.2.circlepath" : "magnifyingglass.circle.fill")
                        .foregroundStyle(s.isRebuildingInBackground ? Color.orange : Color.green)
                    Text(Lp("%@ item indexed", "%@ items indexed", s.fileCount, Format.count(s.fileCount)))
                case .failed:
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(L("Index error"))
                }
                if !app.hasFullDiskAccess {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                        .help(L("Without Full Disk Access, some protected folders aren't searched."))
                }
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(helpText(s))
    }

    private func helpText(_ s: IndexService.Status) -> String {
        var t = L("Search index. Click to open settings.")
        if s.isAddingProtectedFolders { t += "\n" + L("macOS may be asking whether this app can see some folders.") }
        if let b = s.builtAt { t += "\n" + L("Built %@.", Format.date(b)) }
        if let c = s.lastChange { t += "\n" + L("Last change seen %@.", Format.date(c)) }
        return t
    }
}

// MARK: - Access reminder

/// A bar above the file list while search can't see protected folders, so
/// people notice it right away instead of finding the lock in the status bar.
struct AccessReminder: View {
    private var app: AppModel { AppModel.shared }
    @AppStorage(Pref.didOnboard) private var didOnboard = false
    @AppStorage(Pref.hideAccessReminder) private var hidden = false

    var body: some View {
        if didOnboard && !app.hasFullDiskAccess && !hidden && !app.accessReminderSnoozed {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("Search can't see some of your files yet.")).fontWeight(.semibold)
                        Text(L("Allow Full Disk Access, then come back here, so every file can be found."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Allow Full Disk Access…")) { AppModel.openFullDiskAccessSettings() }
                        .buttonStyle(.borderedProminent)
                    Button(L("Not Now")) { app.accessReminderSnoozed = true }
                    Menu {
                        Button(L("Don't Remind Me Again")) { hidden = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(L("More options"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                Divider()
            }
        }
    }
}

// MARK: - Panes

struct PaneView: View {
    let model: ExplorerModel

    var body: some View {
        Group {
            if model.pane == .preview, let item = model.singleSelection, !item.isFolder, !item.isMissing, item.isCloudOnly {
                // Previewing would download it: offer that instead.
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "icloud.and.arrow.down").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text(L("This file is only in the cloud.")).font(.headline)
                    Text(L("Download it to see a preview.")).foregroundStyle(.secondary)
                    Button(L("Download Now")) { CloudFiles.download([item.url], model: model) }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else if model.pane == .preview, let item = model.singleSelection, !item.isFolder, !item.isMissing {
                QuickLookPreview(url: item.url)
            } else if model.pane == .preview, model.selectedRows.isEmpty {
                VStack {
                    Spacer()
                    Text(L("Select a file to preview.")).foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                DetailsPane(model: model)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let v = QLPreviewView(frame: .zero, style: .normal)!
        v.autostarts = true
        v.shouldCloseWithWindow = false
        v.previewItem = url as NSURL
        return v
    }

    func updateNSView(_ v: QLPreviewView, context: Context) {
        if (v.previewItem as? NSURL) as URL? != url { v.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ v: QLPreviewView, coordinator: ()) {
        v.close()
    }
}

struct DetailsPane: View {
    let model: ExplorerModel
    @ViewState private var thumbnail: NSImage?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let item = model.singleSelection {
                    single(item)
                } else if model.selectedRows.count > 1 {
                    let n = model.selectedRows.count
                    Image(systemName: "doc.on.doc").font(.system(size: 56)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                    Text(Lp("%@ item selected", "%@ items selected", n, Format.count(n))).font(.title3.bold())
                    row(L("Total size"), Format.size(model.listData.totalSize(model.selectedRows)))
                } else if let folder = model.currentFolder {
                    Image(nsImage: IconCache.pathIcon(folder.path)).resizable().frame(width: 96, height: 96)
                        .frame(maxWidth: .infinity)
                    Text(FileItem.displayName(folder)).font(.title3.bold())
                    row(L("Items"), Format.count(model.listData.count))
                    row(L("Location"), (folder.path as NSString).abbreviatingWithTildeInPath)
                } else {
                    Text(L("Select an item to see its details.")).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func single(_ item: FileItem) -> some View {
        let icon = thumbnail ?? IconCache.icon(for: item)
        Image(nsImage: icon)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 200)
            .task(id: item.url) {
                thumbnail = nil
                thumbnail = ThumbnailCache.shared.thumbnail(for: item, size: 256) { img in thumbnail = img }
            }
        Text(item.name).font(.title3.bold()).textSelection(.enabled)
        Text(item.kind).foregroundStyle(.secondary)
        Divider()
        if let s = item.size { row(L("Size"), s < 1024 ? Format.size(s) : L("%@ (%@ bytes)", Format.size(s), Format.count(Int(s)))) }
        row(L("Date modified"), Format.date(item.modified))
        row(L("Date created"), Format.date(item.created))
        if !item.tags.isEmpty { row(L("Tags"), item.tags.map(\.name).joined(separator: ", ")) }
        VStack(alignment: .leading, spacing: 2) {
            Text(L("Location")).font(.caption).foregroundStyle(.secondary)
            Button {
                model.navigate(to: item.parent, select: [item.url])
            } label: {
                Text((item.parent.path as NSString).abbreviatingWithTildeInPath)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .help(L("Open the folder that holds this item"))
        }
        if item.isMissing {
            Label(L("This item no longer exists."), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}
