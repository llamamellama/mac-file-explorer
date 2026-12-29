import AppKit

/// Right-click menus for items and for the folder background.
@MainActor
enum MenuBuilder {
    static func addItemMenu(to menu: NSMenu, model m: ExplorerModel, controller: FileListController) {
        let items = m.selectedItems
        guard !items.isEmpty else { return }
        let urls = items.map(\.url)
        let single = items.count == 1 ? items[0] : nil
        let folders = items.filter(\.isFolder)
        let files = items.filter { !$0.isFolder }

        let open = ActionMenuItem(L("Open"), symbol: "arrow.up.forward.app") { m.openSelection() }
        menu.addItem(open)
        if let f = single, f.isFolder {
            menu.addItem(ActionMenuItem(L("Open in New Tab"), symbol: "plus.square.on.square") {
                TabCoordinator.openTab(path: f.url.path, from: m.window)
            })
            menu.addItem(ActionMenuItem(L("Open in New Window"), symbol: "macwindow.badge.plus") {
                TabCoordinator.openWindow(path: f.url.path)
            })
        }
        if !files.isEmpty {
            menu.addItem(openWithItem(files.map(\.url)))
        }
        if m.isSearching {
            menu.addItem(ActionMenuItem(L("Open File Location"), symbol: "folder") { m.openFileLocation() })
        }
        // Files only in the cloud, and folders in the cloud (which may hold some).
        let cloudOnly = items.filter { $0.isCloudOnly || ($0.isFolder && $0.isInCloud) }.map(\.url)
        let downloaded = items.filter { $0.isInCloud && !$0.isCloudOnly }.map(\.url)
        if !cloudOnly.isEmpty || !downloaded.isEmpty { menu.addItem(.separator()) }
        if !cloudOnly.isEmpty {
            menu.addItem(ActionMenuItem(L("Download Now"), symbol: "icloud.and.arrow.down") { CloudFiles.download(cloudOnly, model: m) })
        }
        if !downloaded.isEmpty {
            menu.addItem(ActionMenuItem(L("Remove Download"), symbol: "icloud.slash") { CloudFiles.removeDownload(downloaded, model: m) })
        }

        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(L("Cut"), symbol: "scissors") { FileActions.cut(m) })
        menu.addItem(ActionMenuItem(L("Copy"), symbol: "doc.on.doc") { FileActions.copy(m) })
        menu.addItem(ActionMenuItem(L("Duplicate"), symbol: "plus.square.on.square") { FileActions.duplicate(m.selectedURLs, model: m) })
        if let f = single, f.isFolder, AppModel.shared.canPaste {
            menu.addItem(ActionMenuItem(L("Paste into Folder"), symbol: "doc.on.clipboard") { FileActions.paste(into: f.url, model: m) })
        }
        menu.addItem(ActionMenuItem(L("Copy as Path"), symbol: "link") { FileActions.copyPaths(urls) })

        menu.addItem(.separator())
        if single != nil {
            menu.addItem(ActionMenuItem(L("Rename"), symbol: "pencil") { controller.beginRenameSelection() })
        } else if urls.count > 1 {
            menu.addItem(ActionMenuItem(Lp("Rename %@ Item…", "Rename %@ Items…", urls.count, Format.count(urls.count)), symbol: "pencil") {
                controller.beginRenameSelection()
            })
        }
        menu.addItem(ActionMenuItem(L("Move to Trash"), symbol: "trash") { FileActions.trash(urls, model: m) })
        menu.addItem(ActionMenuItem(L("Delete Permanently…"), symbol: "trash.slash") { FileActions.deletePermanently(urls, model: m) })

        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(L("Compress to ZIP File"), symbol: "archivebox") { FileActions.compress(urls, model: m) })
        if let f = single, FileActions.isArchive(f.url) {
            menu.addItem(ActionMenuItem(L("Extract All"), symbol: "arrow.up.bin") { FileActions.extract(f.url, model: m) })
        }
        menu.addItem(ActionMenuItem(L("Create Shortcut (Alias)"), symbol: "arrowshape.turn.up.right") { FileActions.makeAlias(urls, model: m) })
        if folders.count == items.count {
            let allPinned = folders.allSatisfy { AppModel.shared.isPinned($0.url) }
            if allPinned {
                menu.addItem(ActionMenuItem(L("Unpin from Quick Access"), symbol: "pin.slash") {
                    for f in folders { AppModel.shared.unpin(f.url) }
                })
            } else {
                menu.addItem(ActionMenuItem(L("Pin to Quick Access"), symbol: "pin") {
                    for f in folders { AppModel.shared.pin(f.url) }
                })
            }
        }
        let share = NSSharingServicePicker(items: urls).standardShareMenuItem
        menu.addItem(share)
        menu.addItem(TagUI.menuItem(for: items, model: m))

        menu.addItem(.separator())
        if let f = single, f.isFolder {
            menu.addItem(ActionMenuItem(L("Open in Terminal"), symbol: "terminal") { FileActions.openInTerminal(f.url) })
        }
        menu.addItem(ActionMenuItem(L("Show in Finder"), symbol: "magnifyingglass") { FileActions.revealInFinder(urls) })
        menu.addItem(ActionMenuItem(L("Properties"), symbol: "info.circle") { m.propertiesTarget = .init(urls: urls) })
    }

    static func addBackgroundMenu(to menu: NSMenu, model m: ExplorerModel, controller: FileListController) {
        let view = NSMenuItem(title: L("View"), action: nil, keyEquivalent: "")
        let viewMenu = NSMenu()
        for mode in ViewMode.allCases {
            let item = ActionMenuItem(mode.title) { m.setViewMode(mode) }
            item.state = m.viewMode == mode ? .on : .off
            viewMenu.addItem(item)
        }
        view.submenu = viewMenu
        menu.addItem(view)
        menu.addItem(sortMenuItem(m))
        if !m.isSearching { menu.addItem(groupMenuItem(m)) }
        menu.addItem(ActionMenuItem(L("Refresh"), symbol: "arrow.clockwise") { m.refresh() })

        guard let folder = m.targetFolder else { return }
        menu.addItem(.separator())
        let paste = ActionMenuItem(L("Paste"), symbol: "doc.on.clipboard") { FileActions.paste(model: m) }
        paste.isEnabled = AppModel.shared.canPaste
        menu.addItem(paste)
        let new = NSMenuItem(title: L("New"), action: nil, keyEquivalent: "")
        new.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil)
        let newMenu = NSMenu()
        newMenu.addItem(ActionMenuItem(L("Folder"), symbol: "folder.badge.plus") { FileActions.newFolder(in: m) })
        newMenu.addItem(ActionMenuItem(L("Text Document"), symbol: "doc.text") { FileActions.newTextDocument(in: m) })
        new.submenu = newMenu
        menu.addItem(new)

        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(L("Open in Terminal"), symbol: "terminal") { FileActions.openInTerminal(folder) })
        menu.addItem(ActionMenuItem(L("Show in Finder"), symbol: "magnifyingglass") { FileActions.revealInFinder([folder]) })
        if !AppModel.shared.isPinned(folder) {
            menu.addItem(ActionMenuItem(L("Pin to Quick Access"), symbol: "pin") { AppModel.shared.pin(folder) })
        }
        menu.addItem(ActionMenuItem(L("Properties"), symbol: "info.circle") { m.propertiesTarget = .init(urls: [folder]) })
    }

    static func sortMenuItem(_ m: ExplorerModel) -> NSMenuItem {
        let item = NSMenuItem(title: L("Sort By"), action: nil, keyEquivalent: "")
        let menu = NSMenu()
        let keys: [SortKey] = m.isSearching ? [.relevance, .name, .folder, .modified, .kind, .size]
                                            : [.name, .modified, .kind, .size, .created, .ext]
        for k in keys {
            let i = ActionMenuItem(k.title) { m.setSort(k, ascending: m.activeSortKey == k ? m.activeSortAscending : nil) }
            i.state = m.activeSortKey == k ? .on : .off
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let asc = ActionMenuItem(L("Ascending")) { m.setSort(m.activeSortKey, ascending: true) }
        asc.state = m.activeSortAscending ? .on : .off
        let desc = ActionMenuItem(L("Descending")) { m.setSort(m.activeSortKey, ascending: false) }
        desc.state = m.activeSortAscending ? .off : .on
        menu.addItem(asc)
        menu.addItem(desc)
        item.submenu = menu
        return item
    }

    static func groupMenuItem(_ m: ExplorerModel) -> NSMenuItem {
        let item = NSMenuItem(title: L("Group By"), action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for g in GroupBy.allCases {
            let i = ActionMenuItem(g.title) { m.setGroupBy(g) }
            i.state = m.groupBy == g ? .on : .off
            menu.addItem(i)
        }
        item.submenu = menu
        return item
    }

    static func openWithItem(_ urls: [URL]) -> NSMenuItem {
        let item = NSMenuItem(title: L("Open With"), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "square.grid.3x3.square", accessibilityDescription: nil)
        let menu = NSMenu()
        if let first = urls.first {
            let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: first)
            var apps = NSWorkspace.shared.urlsForApplications(toOpen: first)
            if let d = defaultApp {
                apps.removeAll { $0 == d }
                apps.insert(d, at: 0)
            }
            for (k, app) in apps.prefix(20).enumerated() {
                var name = FileManager.default.displayName(atPath: app.path)
                if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
                if k == 0 && app == defaultApp { name = L("%@ (default)", name) }
                let i = ActionMenuItem(name) { FileActions.open(urls, with: app) }
                let icon = NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                i.image = icon
                menu.addItem(i)
                if k == 0 && app == defaultApp && apps.count > 1 { menu.addItem(.separator()) }
            }
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(L("Other…")) { FileActions.chooseAppAndOpen(urls) })
        item.submenu = menu
        return item
    }
}
