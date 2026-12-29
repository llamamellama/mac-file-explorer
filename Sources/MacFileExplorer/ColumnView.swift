import AppKit
import ExplorerCore

/// Column view, like Finder's. The current folder is the main file list, so
/// selecting, menus, renaming, drag and drop and Quick Look all work as in
/// the other views. The folders above it, from Home (or the top of the
/// drive), sit to its left; the folder selected in it is previewed to its
/// right. Clicking in a side column goes there. Side columns list folders
/// first, by name, as Finder's do.
@MainActor
final class ColumnStrip: NSObject {
    let scroll = NSScrollView()
    private let stack = NSStackView()
    private var sideColumns: [PathColumn] = []
    private var preview: PathColumn?
    private weak var main: NSView?
    private var mainWidth: NSLayoutConstraint?
    private var lastCurrent: URL?
    private var lastRoot: URL?
    private var lastPreviewShown = false
    private var previewWork: DispatchWorkItem?
    /// Where a click in a side column goes: the folder to open, and the item
    /// to select in it.
    var onPick: ((URL, URL?) -> Void)?

    static let columnWidth: CGFloat = 240
    static let mainColumnWidth: CGFloat = 300

    override init() {
        super.init()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        stack.orientation = .horizontal
        stack.spacing = 1
        stack.alignment = .top
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        let clip = FlippedClipView()
        clip.drawsBackground = false
        scroll.contentView = clip
        scroll.documentView = stack
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: clip.topAnchor),
            stack.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
        ])
    }

    /// Puts the main list in the strip.
    func attach(main view: NSView) {
        main = view
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        mainWidth = view.widthAnchor.constraint(equalToConstant: ColumnStrip.mainColumnWidth)
        mainWidth?.isActive = true
        view.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true
    }

    /// Takes the main list back out, for the other views.
    func detach() -> NSView? {
        guard let view = main else { return nil }
        mainWidth?.isActive = false
        stack.removeArrangedSubview(view)
        view.removeFromSuperview()
        for c in sideColumns { c.removeFromStack(stack) }
        preview?.removeFromStack(stack)
        sideColumns = []
        preview = nil
        previewWork?.cancel()
        previewWork = nil
        main = nil
        lastCurrent = nil
        lastRoot = nil
        lastPreviewShown = false
        return view
    }

    /// How the side columns list their folders: as the main list does.
    struct Arrangement: Equatable, Sendable {
        var sort: SortKey = .name
        var ascending = true
        var foldersFirst = true
        var showHidden = false
        var showExtensions = true
    }

    /// Rebuilds the side columns for the current folder and the selection.
    /// `reload` reads every column's folder again, as when the main list
    /// reloads (a refresh, a change on disk, hidden items turned on).
    func update(current: URL?, selectedFolder: URL?, arrangement: Arrangement, reload: Bool) {
        guard main != nil, let current = current?.standardizedFileURL else { return }
        let moved = current.path != lastCurrent?.path
        if moved || lastRoot == nil {
            // As in Finder, the columns start at Home for anything in it, and
            // at the top of the drive for anything else. Worked out once per
            // folder: finding the drive can be slow on a network mount.
            lastRoot = ColumnStrip.root(for: current)
            lastCurrent = current
        }
        let chain = ancestors(from: lastRoot!, to: current)
        // Side columns: each shows a folder, with the next one on the way
        // highlighted.
        while sideColumns.count > chain.count { sideColumns.removeLast().removeFromStack(stack) }
        for (i, folder) in chain.enumerated() {
            let next = i + 1 < chain.count ? chain[i + 1] : current
            if i >= sideColumns.count {
                let c = PathColumn(width: ColumnStrip.columnWidth) { [weak self] picked, folder in self?.picked(picked, in: folder) }
                sideColumns.append(c)
                stack.insertArrangedSubview(c.scroll, at: i)
                c.pin(to: stack)
            }
            sideColumns[i].show(folder: folder, highlight: next, arrangement: arrangement, force: reload)
        }
        // The preview column for a selected folder. While arrow keys move
        // through folders, it waits a moment so each one doesn't start a
        // listing of its own.
        previewWork?.cancel()
        previewWork = nil
        if let folder = selectedFolder?.standardizedFileURL {
            if preview == nil {
                let c = PathColumn(width: ColumnStrip.columnWidth) { [weak self] picked, folder in self?.picked(picked, in: folder) }
                preview = c
                stack.addArrangedSubview(c.scroll)
                c.pin(to: stack)
            }
            let show = { [weak self] in
                guard let self, let p = self.preview else { return }
                p.show(folder: folder, highlight: nil, arrangement: arrangement, force: reload)
            }
            if reload || preview?.folder == nil {
                show()
            } else {
                preview?.clearIfNot(folder)
                let work = DispatchWorkItem { MainActor.assumeIsolated { show() } }
                previewWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
            }
        } else if let p = preview {
            p.removeFromStack(stack)
            preview = nil
        }
        // Keep the current folder in view when it changes, but leave the
        // strip where the user scrolled it otherwise.
        let previewShown = preview != nil
        if moved || previewShown != lastPreviewShown { scrollToMain() }
        lastPreviewShown = previewShown
    }

    /// Keeps the current folder's column in view.
    private func scrollToMain() {
        guard let main else { return }
        stack.layoutSubtreeIfNeeded()
        var target = main.frame
        if let p = preview?.scroll { target = target.union(p.frame) }
        scroll.contentView.scrollToVisible(target)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func picked(_ item: FileItem, in folder: URL) {
        if item.isFolder {
            // Clicking the folder that's already open does nothing.
            if item.url.standardizedFileURL.path != lastCurrent?.path { onPick?(item.url, nil) }
        } else {
            onPick?(folder, item.url)
        }
    }

    /// Redraws the side columns' rows, as when items are cut.
    func refreshVisible() {
        for c in sideColumns { c.redraw() }
        preview?.redraw()
    }

    /// Where the columns start for a folder: Home, or the drive it's on.
    /// Worked out from the path alone, so a drive that stopped answering
    /// can't hold up the window.
    static func root(for url: URL) -> URL {
        let home = AppModel.home.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == home || path.hasPrefix(home + "/") { return URL(fileURLWithPath: home) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Volumes" { return URL(fileURLWithPath: "/Volumes/" + parts[1]) }
        return URL(fileURLWithPath: "/")
    }

    /// The folders from `root` down to, but not including, `current`.
    func ancestors(from root: URL, to current: URL) -> [URL] {
        var out: [URL] = []
        var u = current.deletingLastPathComponent().standardizedFileURL
        while u.path.count >= root.path.count && u.path != current.path {
            out.insert(u, at: 0)
            if u.path == root.path || u.path == "/" { break }
            u = u.deletingLastPathComponent().standardizedFileURL
        }
        return out.filter { $0.path == root.path || $0.path.hasPrefix(root.path == "/" ? "/" : root.path + "/") }
    }

    var hasPreview: Bool { preview != nil }

    #if DEBUG
    /// The side columns' folders, left to right.
    var debugFolders: [String] { sideColumns.map { $0.folder?.lastPathComponent ?? "-" } + [preview.map { "preview:" + ($0.folder?.lastPathComponent ?? "-") } ?? ""] }

    /// The middle of the row for `name` in side column `column`, in window
    /// coordinates, for a test click.
    func debugPoint(column: Int, name: String) -> NSPoint? {
        guard column < sideColumns.count else { return nil }
        return sideColumns[column].debugPoint(name)
    }
    #endif
}

/// A clip view that lays out from the top, so columns hang down.
private final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}

/// A side column's table. It never takes the keyboard, so typing and the
/// arrow keys stay with the main list; clicks still go to the column.
private final class SideTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

/// One read-only column: a folder's items, one highlighted.
@MainActor
private final class PathColumn: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = NSScrollView()
    private let table = SideTable()
    private(set) var folder: URL?
    private var items: [FileItem] = []
    private var rowByPath: [String: Int] = [:]
    private var highlight: URL?
    /// How the items were listed; a change means listing them again.
    private var loaded: ColumnStrip.Arrangement?
    private var arrangement = ColumnStrip.Arrangement()
    /// Watches the folder, so the column follows changes made elsewhere.
    private var watcher: FolderWatcher?
    private var reloadScheduled = false
    private var loading = false
    private var reloadAgain = false
    private var lastHighlight: String?
    /// Clicks report the item and the folder this column shows now.
    private let onPick: (FileItem, URL) -> Void
    private var generation = 0
    private var flag: CancellationFlag?
    private var constraints: [NSLayoutConstraint] = []

    /// Side columns read folders on their own queue, so a slow drive
    /// doesn't hold up the main list's loading.
    private static let queue = DispatchQueue(label: "MacFileExplorer.columns", qos: .userInitiated, attributes: .concurrent)

    init(width: CGFloat, onPick: @escaping (FileItem, URL) -> Void) {
        self.onPick = onPick
        super.init()
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        col.width = width - 20
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 22
        table.style = .fullWidth
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.focusRingType = .none
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        constraints = [scroll.widthAnchor.constraint(equalToConstant: width)]
        NSLayoutConstraint.activate(constraints)
    }

    deinit { flag?.cancel() }

    func redraw() {
        let rows = table.selectedRowIndexes
        table.reloadData()
        table.selectRowIndexes(rows, byExtendingSelection: false)
    }

    func pin(to stack: NSStackView) {
        let c = scroll.heightAnchor.constraint(equalTo: stack.heightAnchor)
        c.isActive = true
        constraints.append(c)
    }

    func removeFromStack(_ stack: NSStackView) {
        flag?.cancel()
        watcher = nil
        NSLayoutConstraint.deactivate(constraints.filter { $0.secondItem === stack })
        stack.removeArrangedSubview(scroll)
        scroll.removeFromSuperview()
    }

    /// Empties the column if it's about to show another folder, so it never
    /// shows the last one's items under the new selection.
    func clearIfNot(_ new: URL) {
        guard folder?.path != new.path else { return }
        flag?.cancel()
        generation += 1
        folder = nil
        watcher = nil
        loaded = nil
        loading = false
        lastHighlight = nil
        items = []
        rowByPath = [:]
        table.reloadData()
    }

    func show(folder new: URL, highlight next: URL?, arrangement a: ColumnStrip.Arrangement, force: Bool) {
        let newFolder = folder?.path != new.path
        let sameListing = !newFolder && loaded?.showHidden == a.showHidden && loaded?.sort == a.sort
            && loaded?.ascending == a.ascending && loaded?.foldersFirst == a.foldersFirst
        let extChanged = a.showExtensions != arrangement.showExtensions
        folder = new
        arrangement = a
        highlight = next?.standardizedFileURL
        let newHighlight = highlight?.path != lastHighlight
        lastHighlight = highlight?.path
        if sameListing && !force {
            if extChanged { table.reloadData() }
            selectHighlight(scroll: newHighlight)
            return
        }
        // Being listed already: list it again after that, not instead, so a
        // folder that keeps changing still shows up.
        if sameListing && loading {
            reloadAgain = true
            return
        }
        if newFolder {
            items = []
            rowByPath = [:]
            table.reloadData()
        }
        flag?.cancel()
        let flag = CancellationFlag()
        self.flag = flag
        generation += 1
        let g = generation
        loaded = a
        loading = true
        reloadAgain = false
        let needsWatcher = newFolder || watcher == nil
        let index = a.sort == .size ? AppModel.shared.indexService.index : nil
        // Everything that touches the drive happens here, not on the main
        // thread: a drive that stopped answering must not stop the window.
        PathColumn.queue.async { [weak self] in
            guard !flag.isCancelled else { return }
            let label = needsWatcher ? FileItem.displayName(new) : nil
            let fresh = needsWatcher ? FolderWatcher(url: new) { [weak self] in self?.scheduleReload() } : nil
            var list = (try? FolderLoader.load(new, showHidden: a.showHidden)) ?? []
            if let totals = index?.folderTotals(inside: FolderWatcher.canonical(new.path)) {
                for k in list.indices where list[k].isFolder || list[k].isPackage {
                    if let t = totals[list[k].name.precomposedStringWithCanonicalMapping] { list[k].size = Int64(clamping: t.bytes) }
                }
            }
            // The same order as the main list (without its groups).
            let sorted = ListData.sortedItems(list, sort: a.sort == .relevance || a.sort == .folder ? .name : a.sort,
                                              ascending: a.ascending, foldersFirst: a.foldersFirst)
            var rows: [String: Int] = [:]
            for (i, item) in sorted.enumerated() { rows[item.url.standardizedFileURL.path] = i }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, g == self.generation, !flag.isCancelled else { return }
                    self.loading = false
                    if let label { self.table.setAccessibilityLabel(label) }
                    if needsWatcher { self.watcher = fresh }
                    self.items = sorted
                    self.rowByPath = rows
                    self.table.reloadData()
                    self.selectHighlight(scroll: newFolder || newHighlight)
                    if self.reloadAgain { self.scheduleReload() }
                }
            }
        }
    }

    /// `scroll` only when the folder or highlight is new, so a change on disk
    /// doesn't pull the column away from where it was scrolled to.
    private func selectHighlight(scroll: Bool) {
        guard let h = highlight, let row = rowByPath[h.path] else {
            table.deselectAll(nil)
            return
        }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        if scroll { table.scrollRowToVisible(row) }
    }

    /// Something changed in the folder: list it again in a moment, once
    /// for a burst of changes.
    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reloadScheduled = false
                guard let folder = self.folder else { return }
                self.show(folder: folder, highlight: self.highlight, arrangement: self.arrangement, force: true)
            }
        }
    }

    @objc private func clicked() {
        let row = table.clickedRow
        guard row >= 0, row < items.count, let folder else { return }
        onPick(items[row], folder)
    }

    #if DEBUG
    func debugPoint(_ name: String) -> NSPoint? {
        guard let row = items.firstIndex(where: { $0.name == name }) else { return nil }
        table.scrollRowToVisible(row)
        let r = table.rect(ofRow: row)
        return table.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
    }
    #endif

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let cell = tableView.makeView(withIdentifier: NameCell.identifier, owner: nil) as? NameCell ?? NameCell()
        let name = item.displayName(showExtensions: arrangement.showExtensions)
        cell.textField?.attributedStringValue = NameCell.badged(
            NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]),
            cloudOnly: item.isCloudOnly, tags: item.tags)
        cell.textField?.setAccessibilityLabel(NameCell.accessibleName(name, item: item))
        cell.imageView?.image = IconCache.icon(for: item)
        // Hidden and cut items are dimmed, as in the main list.
        cell.alphaValue = item.isHidden || AppModel.shared.cutURLs.contains(item.url) ? 0.5 : 1
        return cell
    }
}
