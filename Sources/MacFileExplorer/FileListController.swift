import AppKit
import ExplorerCore
import Quartz

/// The file list: a native table for Details view, a collection view for
/// the icon views. Both share data, selection, menus, drag and drop,
/// inline rename and Quick Look.
@MainActor
final class FileListController: NSObject {
    weak var model: ExplorerModel?
    let container = NSView()
    let table = FileTableView()
    let collection = FileCollectionView()
    private let tableScroll = NSScrollView()
    private let collectionScroll = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "")
    /// Column view: the main table sits inside it, between side columns.
    private let strip = ColumnStrip()
    private var inColumns = false
    private var tableEdges: [NSLayoutConstraint] = []
    private var savedHeader: NSTableHeaderView?
    /// The folder the drag in progress would go into, as last shown.
    private var dropTarget: URL?
    /// Cloud-only files the user agreed to download when Quick Look opened.
    private var quickLookAllowed: Set<URL> = []
    /// The Name column's width in Details, put back after Columns.
    private var savedNameWidth: CGFloat?
    /// The empty-folder message sits in the middle of the list: of the whole
    /// area normally, of the current folder's column in Columns.
    private var emptyCenter: NSLayoutConstraint?

    private(set) var data: ListData = .empty
    private var rowMap: [RowKind]?       // nil when there are no group headers
    private var itemToRow: [Int] = []
    private(set) var mode: ViewMode = .details
    private var usesTable = true
    private var suppressSelection = false
    private var contextKey = ""
    private var showExtensions = true

    private(set) var isRenaming = false
    /// When a letter was last typed to jump to a file by name.
    var lastTypeSelect = Date.distantPast
    private var renameField: NSTextField?
    private var renameURL: URL?
    private var renameCancelled = false

    enum RowKind { case header(Int), item(Int) }

    struct Column {
        let id: String
        let title: String
        let width: CGFloat
        let sortKey: SortKey
        var alignRight = false
    }

    static let columns: [Column] = [
        Column(id: "name", title: L("Name"), width: 300, sortKey: .name),
        Column(id: "folder", title: L("Folder"), width: 340, sortKey: .folder),
        Column(id: "modified", title: L("Date Modified"), width: 150, sortKey: .modified),
        Column(id: "kind", title: L("Type"), width: 170, sortKey: .kind),
        Column(id: "size", title: L("Size"), width: 90, sortKey: .size, alignRight: true),
        Column(id: "created", title: L("Date Created"), width: 150, sortKey: .created),
        Column(id: "ext", title: L("Extension"), width: 80, sortKey: .ext),
    ]

    override init() {
        super.init()
        setUpTable()
        setUpCollection()
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 4
        for v in [tableScroll, collectionScroll, strip.scroll, emptyLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        tableEdges = edges(of: tableScroll)
        NSLayoutConstraint.activate(tableEdges + edges(of: strip.scroll))
        strip.scroll.isHidden = true
        strip.onPick = { [weak self] folder, select in
            self?.model?.navigate(to: folder, select: select.map { [$0] } ?? [])
        }
        NSLayoutConstraint.activate([
            collectionScroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            collectionScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            collectionScroll.topAnchor.constraint(equalTo: container.topAnchor),
            collectionScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            emptyLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 60),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, multiplier: 0.8),
        ])
        collectionScroll.isHidden = true
        centerEmptyLabel(on: container)
    }

    private func centerEmptyLabel(on v: NSView) {
        emptyCenter?.isActive = false
        emptyCenter = emptyLabel.centerXAnchor.constraint(equalTo: v.centerXAnchor)
        emptyCenter?.isActive = true
    }

    private func edges(of v: NSView) -> [NSLayoutConstraint] {
        [v.leadingAnchor.constraint(equalTo: container.leadingAnchor),
         v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
         v.topAnchor.constraint(equalTo: container.topAnchor),
         v.bottomAnchor.constraint(equalTo: container.bottomAnchor)]
    }

    #if DEBUG
    /// What VoiceOver reads for each name in the list that's on screen.
    func debugAccessibleNames() -> [String] {
        guard usesTable else { return [] }
        let rows = table.rows(in: table.visibleRect)
        guard let col = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "name" }) else { return [] }
        return (rows.location..<(rows.location + rows.length)).compactMap {
            (table.view(atColumn: col, row: $0, makeIfNecessary: false) as? NSTableCellView)?.textField?.accessibilityLabel()
        }
    }

    var debugFocus: String {
        guard let fr = container.window?.firstResponder else { return "nothing" }
        if fr === table { return "main list" }
        return String(describing: type(of: fr))
    }

    var debugStrip: ColumnStrip { strip }
    #endif

    // MARK: - Column view

    /// Moves the table into the column strip or back.
    private func setColumns(_ on: Bool) {
        guard on != inColumns else { return }
        // Moving the table to another view takes the keyboard from it; give
        // it back if the list had it.
        let window = container.window
        let fr = window?.firstResponder
        let hadFocus = fr === table || fr === collection || fr === window || fr == nil
        inColumns = on
        if on {
            savedNameWidth = table.tableColumns.first { $0.identifier.rawValue == "name" }?.width
            NSLayoutConstraint.deactivate(tableEdges)
            strip.attach(main: tableScroll)
            strip.scroll.isHidden = false
            savedHeader = table.headerView
            table.headerView = nil
            centerEmptyLabel(on: tableScroll)
        } else {
            centerEmptyLabel(on: container)
            if let v = strip.detach() {
                v.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(v, positioned: .below, relativeTo: emptyLabel)
                tableEdges = edges(of: v)
                NSLayoutConstraint.activate(tableEdges)
            }
            strip.scroll.isHidden = true
            if let h = savedHeader { table.headerView = h }
            if let w = savedNameWidth, let col = table.tableColumns.first(where: { $0.identifier.rawValue == "name" }) {
                col.width = w
            }
            // With the header back, the top of the list is above y = 0.
            tableScroll.tile()
            if table.numberOfRows > 0 {
                let sel = table.selectedRowIndexes.first ?? 0
                table.scrollRowToVisible(min(sel, table.numberOfRows - 1))
            }
        }
        if hadFocus, let window { window.makeFirstResponder(usesTable || on ? table : collection) }
    }

    /// Refreshes the side columns after the folder or the selection changes.
    /// `reload` when the list itself was reloaded, so they read their
    /// folders again too.
    private func updateStrip(reload: Bool) {
        guard inColumns, let m = model else { return }
        let sel = selectedItemIndexes
        var folder: URL?
        if sel.count == 1, let i = sel.first, i < data.count, data.item(i).isFolder { folder = data.item(i).url }
        let arrangement = ColumnStrip.Arrangement(sort: m.sortKey, ascending: m.sortAscending,
                                                  foldersFirst: UserDefaults.standard.bool(forKey: Pref.foldersFirst),
                                                  showHidden: m.showHidden, showExtensions: showExtensions)
        strip.update(current: m.currentFolder, selectedFolder: folder, arrangement: arrangement, reload: reload)
    }

    // MARK: - Setup

    private func setUpTable() {
        table.controller = self
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.allowsTypeSelect = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 8, height: 2)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.menu = NSMenu()
        table.menu?.delegate = self
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        table.draggingDestinationFeedbackStyle = .regular

        for c in FileListController.columns {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.id))
            col.title = c.title
            col.width = c.width
            col.minWidth = 50
            col.sortDescriptorPrototype = NSSortDescriptor(key: c.id, ascending: true)
            if c.alignRight { col.headerCell.alignment = .right }
            table.addTableColumn(col)
        }
        let headerMenu = NSMenu()
        headerMenu.delegate = self
        table.headerView?.menu = headerMenu
        applyHiddenColumns(search: false)

        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = true
        tableScroll.autohidesScrollers = true
    }

    private func setUpCollection() {
        collection.controller = self
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        layout.sectionInset = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.textBackgroundColor]
        collection.dataSource = self
        collection.delegate = self
        collection.register(FileIconItem.self, forItemWithIdentifier: FileIconItem.identifier)
        collection.register(SectionHeaderView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                            withIdentifier: SectionHeaderView.identifier)
        collection.registerForDraggedTypes([.fileURL])
        collection.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        collection.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        collectionScroll.documentView = collection
        collectionScroll.hasVerticalScroller = true
        collectionScroll.autohidesScrollers = true
    }

    // MARK: - Showing data

    /// Shows new data and selection. Called by the model.
    func show(_ newData: ListData, selection: IndexSet) {
        cancelRename()
        data = newData
        rebuildRowMap()
        let key = contextKeyForModel()
        let newContext = key != contextKey
        contextKey = key
        updateMode()
        suppressSelection = true
        if usesTable {
            applyHiddenColumns(search: data.isSearch)
            updateSortIndicator()
            table.reloadData()
            table.selectRowIndexes(tableRows(for: selection), byExtendingSelection: false)
            updateStrip(reload: true)
        } else {
            configureLayout()
            collection.reloadData()
            collection.selectionIndexPaths = indexPaths(for: selection)
        }
        suppressSelection = false
        if let first = selection.first {
            scrollTo(item: first)
        } else if newContext {
            scrollToTop()
        }
        updateEmptyLabel()
        QLPreviewPanel.sharedIfVisible?.reloadData()
    }

    /// Applies view settings from the model (view mode, extensions).
    func sync(mode newMode: ViewMode, showExtensions ext: Bool) {
        let changed = newMode != mode || ext != showExtensions
        mode = newMode
        showExtensions = ext
        guard changed else { return }
        let selection = model?.selectedRows ?? []
        show(data, selection: selection)
    }

    func refreshVisible() {
        let selection = model?.selectedRows ?? []
        suppressSelection = true
        if usesTable {
            let rows = table.selectedRowIndexes
            table.reloadData()
            table.selectRowIndexes(rows, byExtendingSelection: false)
        } else {
            collection.reloadData()
            collection.selectionIndexPaths = indexPaths(for: selection)
        }
        suppressSelection = false
        if inColumns { strip.refreshVisible() }
    }

    private func contextKeyForModel() -> String {
        guard let m = model else { return "" }
        return "\(m.location)|\(m.isSearching ? m.trimmedSearch : "")"
    }

    private func updateMode() {
        // Large result sets always use the table.
        let forceTable = data.isSearch && data.count > 5000
        // Search results aren't one folder, so they show as a list.
        let columns = mode == .columns && !data.isSearch
        let wantTable = mode == .details || forceTable || columns || (mode == .columns && data.isSearch)
        setColumns(columns)
        if wantTable != usesTable {
            usesTable = wantTable
            tableScroll.isHidden = !wantTable
            collectionScroll.isHidden = wantTable
        }
        let responder = usesTable ? table as NSView : collection
        if let w = container.window, let fr = w.firstResponder,
           fr === table || fr === collection || fr === w, fr !== responder {
            w.makeFirstResponder(responder)
        }
    }

    private func updateEmptyLabel() {
        guard let m = model else { return }
        var text = ""
        if data.count == 0 {
            if let err = m.loadError, !m.isSearching {
                text = err
            } else if m.isSearching {
                text = m.isSearchRunning ? L("Searching…") : (m.searchWaitingForIndex ? m.searchSummary : L("No items match your search."))
            } else if !m.isLoading, m.location != .thisMac {
                text = L("This folder is empty.")
            }
        }
        emptyLabel.stringValue = text
        emptyLabel.isHidden = text.isEmpty
    }

    private func rebuildRowMap() {
        guard data.isGrouped else {
            rowMap = nil
            itemToRow = []
            return
        }
        var map: [RowKind] = []
        var reverse = [Int](repeating: 0, count: data.count)
        for (si, s) in data.sections.enumerated() {
            map.append(.header(si))
            for i in s.range {
                reverse[i] = map.count
                map.append(.item(i))
            }
        }
        rowMap = map
        itemToRow = reverse
    }

    // MARK: - Row mapping

    var tableRowCount: Int { rowMap?.count ?? data.count }

    func itemIndex(forTableRow row: Int) -> Int? {
        guard row >= 0 else { return nil }
        guard let map = rowMap else { return row < data.count ? row : nil }
        guard row < map.count, case let .item(i) = map[row] else { return nil }
        return i
    }

    func tableRow(forItem i: Int) -> Int { rowMap == nil ? i : itemToRow[i] }

    func tableRows(for items: IndexSet) -> IndexSet {
        guard rowMap != nil else { return items }
        return IndexSet(items.compactMap { $0 < itemToRow.count ? itemToRow[$0] : nil })
    }

    func items(forTableRows rows: IndexSet) -> IndexSet {
        guard rowMap != nil else { return rows }
        return IndexSet(rows.compactMap { itemIndex(forTableRow: $0) })
    }

    var collectionSections: [ListData.Section] {
        data.isGrouped ? data.sections : [ListData.Section(title: "", range: 0..<data.count)]
    }

    func itemIndex(for path: IndexPath) -> Int? {
        let sections = collectionSections
        guard path.section < sections.count else { return nil }
        let i = sections[path.section].range.lowerBound + path.item
        return i < data.count ? i : nil
    }

    func indexPath(forItem i: Int) -> IndexPath? {
        for (si, s) in collectionSections.enumerated() where s.range.contains(i) {
            return IndexPath(item: i - s.range.lowerBound, section: si)
        }
        return nil
    }

    func indexPaths(for items: IndexSet) -> Set<IndexPath> {
        Set(items.compactMap { indexPath(forItem: $0) })
    }

    var selectedItemIndexes: IndexSet {
        if usesTable { return items(forTableRows: table.selectedRowIndexes) }
        return IndexSet(collection.selectionIndexPaths.compactMap { itemIndex(for: $0) })
    }

    func select(items: IndexSet) {
        if usesTable {
            table.selectRowIndexes(tableRows(for: items), byExtendingSelection: false)
        } else {
            collection.selectionIndexPaths = indexPaths(for: items)
            selectionChanged()
        }
        if let first = items.first { scrollTo(item: first) }
    }

    func selectAll() {
        if usesTable { table.selectAll(nil) } else { select(items: IndexSet(0..<data.count)) }
    }

    func invertSelection() {
        let current = selectedItemIndexes
        select(items: IndexSet(0..<data.count).subtracting(current))
    }

    private func scrollTo(item i: Int) {
        if usesTable {
            table.scrollRowToVisible(tableRow(forItem: i))
        } else if let p = indexPath(forItem: i) {
            collection.scrollToItems(at: [p], scrollPosition: .nearestHorizontalEdge)
        }
    }

    private func scrollToTop() {
        let scroll = usesTable ? tableScroll : collectionScroll
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        // The table's header floats over the top of the clip view, so y = 0
        // leaves the first row under it. Asking for the first row lets the
        // table allow for the header.
        if usesTable && table.numberOfRows > 0 { table.scrollRowToVisible(0) }
    }

    func focus() {
        container.window?.makeFirstResponder(usesTable ? table : collection)
    }

    fileprivate func selectionChanged() {
        guard !suppressSelection, let m = model else { return }
        m.selectedRows = selectedItemIndexes
        updateStrip(reload: false)
        QLPreviewPanel.sharedIfVisible?.reloadData()
    }

    // MARK: - Columns

    private func applyHiddenColumns(search: Bool) {
        let hidden = Set(UserDefaults.standard.stringArray(forKey: Pref.hiddenColumns) ?? [])
        for col in table.tableColumns {
            let id = col.identifier.rawValue
            if id == "name" {
                // In column view the name fills the column.
                col.width = inColumns ? ColumnStrip.mainColumnWidth - 24 : max(col.width, 50)
                continue
            }
            col.isHidden = inColumns || (id == "folder" ? !search : hidden.contains(id))
        }
    }

    func updateSortIndicator() {
        guard let m = model else { return }
        let key = m.activeSortKey
        suppressSelection = true
        if key == .relevance {
            table.sortDescriptors = []
        } else if let col = FileListController.columns.first(where: { $0.sortKey == key }) {
            table.sortDescriptors = [NSSortDescriptor(key: col.id, ascending: m.activeSortAscending)]
        }
        suppressSelection = false
    }

    private func toggleColumn(_ id: String) {
        var hidden = Set(UserDefaults.standard.stringArray(forKey: Pref.hiddenColumns) ?? [])
        if hidden.contains(id) { hidden.remove(id) } else { hidden.insert(id) }
        UserDefaults.standard.set(Array(hidden), forKey: Pref.hiddenColumns)
        applyHiddenColumns(search: data.isSearch)
    }

    // MARK: - Actions

    @objc func doubleClicked(_ sender: Any?) {
        let row = table.clickedRow
        // A folder header in grouped search results opens that folder.
        if let map = rowMap, row >= 0, row < map.count, case let .header(si) = map[row],
           si < data.sections.count, let path = data.sections[si].path {
            model?.navigate(to: URL(fileURLWithPath: path, isDirectory: true))
            return
        }
        guard let i = itemIndex(forTableRow: row) else { return }
        model?.open(row: i, inNewTab: NSEvent.modifierFlags.contains(.command))
    }

    func openItem(at i: Int, newTab: Bool) {
        model?.open(row: i, inNewTab: newTab)
    }

    /// Keys shared by the table and the icon views. Returns true if handled.
    /// Remembers typing that jumps to a file by name (letters, digits, space).
    func noteTypeSelect(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        if flags.isEmpty, let c = event.charactersIgnoringModifiers?.unicodeScalars.first,
           CharacterSet.alphanumerics.contains(c) || c == " " || CharacterSet.punctuationCharacters.contains(c) {
            lastTypeSelect = Date()
        }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard let m = model else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 36, 76:  // Return, Enter: open (Windows)
            if flags.contains(.command) || flags.isEmpty || flags == .function { m.openSelection(); return true }
        case 49:  // Space: Quick Look
            if flags.isEmpty { toggleQuickLook(); return true }
        case 120:  // F2: rename
            beginRenameSelection()
            return true
        case 96:  // F5: refresh
            m.refresh()
            return true
        case 51, 117:  // Delete / Forward Delete
            // One press, one delete: holding the key doesn't go on to more.
            if event.isARepeat { return true }
            let urls = m.selectedURLs
            guard !urls.isEmpty else { return true }
            // Backspace while typing a name to jump to a file fixes the typing;
            // it doesn't trash the file.
            if flags.isEmpty && Date().timeIntervalSince(lastTypeSelect) < 1.5 {
                NSSound.beep()
                return true
            }
            if flags.contains(.shift) { FileActions.deletePermanently(urls, model: m) } else { FileActions.trash(urls, model: m) }
            return true
        case 125 where flags.contains(.command):  // Cmd+Down: open
            m.openSelection()
            return true
        case 123 where inColumns && flags.intersection([.command, .option, .control, .shift]).isEmpty:  // Left: up a column
            if let current = m.currentFolder, current.path != "/" {
                m.navigate(to: current.deletingLastPathComponent(), select: [current])
            }
            return true
        case 124 where inColumns && flags.intersection([.command, .option, .control, .shift]).isEmpty:  // Right: into a folder
            // The rows are the old folder's until the new one has loaded.
            let sel = selectedItemIndexes
            if !m.isLoading, sel.count == 1, let i = sel.first, i < data.count, data.item(i).isFolder {
                m.navigate(to: data.item(i).url)
            }
            return true
        case 53:  // Escape
            AppModel.shared.clearCut()
            refreshVisible()
            if m.isSearching { m.clearSearch() }
            return true
        default:
            break
        }
        return false
    }

    // MARK: - Rename

    /// One item: rename it in place. Several: open batch rename.
    func beginRenameSelection() {
        if selectedItemIndexes.count > 1 {
            let items = selectedItemIndexes.filter { $0 < data.count }.map { data.item($0) }.filter { !$0.isMissing }
            if !items.isEmpty { model?.batchRenameTarget = BatchRenameTarget(items: items) }
            return
        }
        guard let i = selectedItemIndexes.first else { return }
        beginRename(row: i)
    }

    /// Starts in-place rename. Selects the name without its extension.
    /// `text` puts back a name that couldn't be used, to fix it.
    func beginRename(row i: Int, text: String? = nil) {
        guard i < data.count, let window = container.window else { return }
        cancelRename()
        select(items: IndexSet(integer: i))
        let item = data.item(i)
        let host: NSView
        var frame: NSRect
        if usesTable {
            let r = tableRow(forItem: i)
            table.scrollRowToVisible(r)
            let colIndex = table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
            guard colIndex >= 0 else { return }
            let cell = table.frameOfCell(atColumn: colIndex, row: r)
            frame = NSRect(x: cell.minX + 22, y: cell.minY, width: max(cell.width - 22, 160), height: cell.height)
            host = table
        } else {
            guard let path = indexPath(forItem: i) else { return }
            collection.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            collection.layoutSubtreeIfNeeded()
            guard let cell = collection.item(at: path) as? FileIconItem else { return }
            frame = cell.view.convert(cell.labelFrame, to: collection)
            frame.size.height = max(frame.height, 22)
            frame = frame.insetBy(dx: -4, dy: 0)
            host = collection
        }
        let field = RenameField(frame: frame)
        let shown = text ?? item.name
        field.stringValue = shown
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        host.addSubview(field)
        renameField = field
        renameURL = item.url
        renameCancelled = false
        isRenaming = true
        window.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            let ext = (shown as NSString).pathExtension
            let base = item.isFolder || ext.isEmpty ? shown : (shown as NSString).deletingPathExtension
            editor.selectedRange = NSRange(location: 0, length: (base as NSString).length)
        }
    }

    func cancelRename() {
        guard let field = renameField else { return }
        renameCancelled = true
        renameField = nil
        field.delegate = nil
        field.removeFromSuperview()
        isRenaming = false
    }

    /// Ends rename. `move` is +1 for Tab and -1 for Shift-Tab: rename the
    /// next or previous item, as in Windows.
    private func finishRename(commit: Bool, move: Int = 0) {
        guard let field = renameField, let url = renameURL, let m = model else { return }
        let newName = field.stringValue
        let row = data.row(of: url) ?? selectedItemIndexes.first
        var next: URL?
        if move != 0, !m.isSearching, let r = row, r + move >= 0, r + move < data.count { next = data.url(r + move) }
        renameField = nil
        field.delegate = nil
        field.removeFromSuperview()
        isRenaming = false
        focus()
        guard commit else { return }
        switch FileActions.rename(url, to: newName, model: m, thenRename: next) {
        case .renamed:
            if m.isSearching { m.refresh() }
        case .unchanged:
            if let next, let r = data.row(of: next) { beginRename(row: r) }
        case .editAgain:
            if let r = row { beginRename(row: r, text: newName) }
        }
    }

    // MARK: - Quick Look

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else {
            // Previewing a file that's only in the cloud downloads it; ask first.
            // The panel shows at most 500 items.
            let shown = selectedItemIndexes.filter { $0 < data.count }.prefix(500)
            let cloud = shown.map { data.item($0) }.filter(\.isCloudOnly)
            if !cloud.isEmpty && !CloudFiles.confirmPreviewDownload(cloud.map(\.url), window: model?.window) { return }
            quickLookAllowed = Set(cloud.map(\.url))
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Drag and drop

    func fileURLs(from info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func dragOperation(for info: NSDraggingInfo, into dest: URL) -> NSDragOperation {
        let urls = fileURLs(from: info)
        guard !urls.isEmpty else { return [] }
        if urls.contains(where: { FileIdentity.isInside(dest, $0, followInner: true) }) { return [] }
        let mask = info.draggingSourceOperationMask
        if mask == .copy { return .copy }  // Option held
        let sameVolume = urls.allSatisfy { FileListController.volumeID($0) == FileListController.volumeID(dest) }
        if sameVolume && (mask.contains(.move) || mask.contains(.generic)) {
            if urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == dest.standardizedFileURL }) { return [] }
            return .move
        }
        if mask.contains(.copy) { return .copy }
        return mask.contains(.move) ? .move : []
    }

    func performDrop(_ info: NSDraggingInfo, into dest: URL) -> Bool {
        let op = dragOperation(for: info, into: dest)
        guard !op.isEmpty, let m = model else { return false }
        let urls = fileURLs(from: info)
        AppModel.shared.operations.transfer(urls, to: dest, move: op == .move, undo: m.undoManager) { [weak m] created in
            guard let m else { return }
            if dest.standardizedFileURL == m.currentFolder?.standardizedFileURL { m.reload(select: created) } else { m.reload() }
        }
        return true
    }

    nonisolated static func volumeID(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    // MARK: - Cell content

    func iconImage(for item: FileItem, size: CGFloat, update: @escaping (NSImage) -> Void) -> NSImage {
        if mode.usesThumbnails, size >= 32, let thumb = ThumbnailCache.shared.thumbnail(for: item, size: size, completion: update) {
            return thumb
        }
        return IconCache.icon(for: item)
    }

    func isDimmed(_ item: FileItem) -> Bool {
        AppModel.shared.cutURLs.contains(item.url) || item.isHidden
    }

    func configureLayout() {
        guard let layout = collection.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let width = max(collectionScroll.contentSize.width - 24, 200)
        layout.scrollDirection = mode == .list ? .horizontal : .vertical
        layout.itemSize = FileIconItem.itemSize(for: mode, availableWidth: width)
        layout.headerReferenceSize = collectionSections.count > 1 || data.isGrouped && !data.isSearch ? NSSize(width: width, height: 28) : .zero
        layout.invalidateLayout()
    }
}

// MARK: - NSTableView data source and delegate

extension FileListController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { tableRowCount }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if let map = rowMap, row < map.count, case .header = map[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        itemIndex(forTableRow: row) != nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if let map = rowMap, row < map.count, case let .header(si) = map[row] {
            let v = tableView.makeView(withIdentifier: GroupHeaderCell.identifier, owner: nil) as? GroupHeaderCell ?? GroupHeaderCell()
            let s = data.sections[si]
            v.textField?.stringValue = "\(s.title)  (\(Format.count(s.range.count)))"
            return v
        }
        guard let column = tableColumn, let i = itemIndex(forTableRow: row) else { return nil }
        let item = data.item(i)
        let id = column.identifier.rawValue
        if id == "name" {
            let cell = tableView.makeView(withIdentifier: NameCell.identifier, owner: nil) as? NameCell ?? NameCell()
            let name = item.displayName(showExtensions: showExtensions)
            let terms = data.isSearch ? (model?.highlightTerms ?? []) : []
            cell.textField?.attributedStringValue = NameCell.badged(NameCell.text(
                name, bold: terms, wordStartsOnly: !(model?.searchOptions.matchInsideWords ?? false),
                color: item.isMissing ? .tertiaryLabelColor : .labelColor), cloudOnly: item.isCloudOnly, tags: item.tags)
            cell.textField?.setAccessibilityLabel(NameCell.accessibleName(name, item: item))
            cell.imageView?.image = IconCache.icon(for: item)
            cell.alphaValue = isDimmed(item) ? 0.5 : 1
            var tip = item.isMissing ? L("This item no longer exists.")
                : (item.isCloudOnly ? L("Only in the cloud. Opening it downloads it.") : (data.isSearch ? FileItem.visible(item.name) : nil))
            if !item.tags.isEmpty { tip = [tip, TagUI.tagList(item.tags)].compactMap { $0 }.joined(separator: "\n") }
            cell.toolTip = tip
            return cell
        }
        let cell = tableView.makeView(withIdentifier: TextCell.identifier, owner: nil) as? TextCell ?? TextCell()
        let text: String
        switch id {
        case "folder": text = (item.parent.path as NSString).abbreviatingWithTildeInPath
        case "modified": text = Format.date(item.modified)
        case "created": text = Format.date(item.created)
        case "kind": text = item.kind
        case "size":
            // Nothing readable inside: the size is unknown, not zero.
            text = item.sizeIsPartial && (item.size ?? 0) == 0 ? "—"
                : (item.sizeIsPartial ? "≥ " : "") + Format.sizeKB(item.size)
        case "ext": text = item.isFolder ? "" : item.ext
        default: text = ""
        }
        cell.textField?.stringValue = text
        cell.textField?.alignment = id == "size" ? .right : .left
        cell.textField?.textColor = item.isMissing ? .tertiaryLabelColor : .secondaryLabelColor
        cell.toolTip = id == "folder" ? FileItem.visible(item.parent.path)
            : (id == "size" && item.sizeIsPartial ? L("macOS hasn't let the app read all of this folder, so its full size is unknown. Allow Full Disk Access to see it.") : nil)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        selectionChanged()
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !suppressSelection, let d = tableView.sortDescriptors.first, let key = d.key,
              let col = FileListController.columns.first(where: { $0.id == key }) else { return }
        model?.setSort(col.sortKey, ascending: d.ascending)
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard let i = itemIndex(forTableRow: row), tableColumn?.identifier.rawValue == "name" else { return nil }
        return data.item(i).name
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let i = itemIndex(forTableRow: row) else { return nil }
        return data.url(i) as NSURL
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        dropTarget = nil
        if dropOperation == .on, let i = itemIndex(forTableRow: row), data.item(i).isFolder {
            dropTarget = data.item(i).url
            return dragOperation(for: info, into: data.item(i).url)
        }
        guard let folder = model?.targetFolder else { return [] }
        dropTarget = folder
        tableView.setDropRow(-1, dropOperation: .on)
        return dragOperation(for: info, into: folder)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        // Into the folder that was highlighted, even if the list has moved
        // under it since.
        guard let folder = dropTarget else { return false }
        return performDrop(info, into: folder)
    }
}

// MARK: - NSCollectionView data source and delegate

extension FileListController: NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout {
    func numberOfSections(in collectionView: NSCollectionView) -> Int { collectionSections.count }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        collectionSections[section].range.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: FileIconItem.identifier, for: indexPath) as! FileIconItem
        guard let i = itemIndex(for: indexPath) else { return cell }
        let item = data.item(i)
        let size = mode.iconSize
        let url = item.url
        let image = iconImage(for: item, size: size) { [weak cell] img in
            if cell?.representedURL == url { cell?.iconView.image = img }
        }
        cell.configure(item: item, mode: mode, image: image, showExtensions: showExtensions, dimmed: isDimmed(item))
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let v = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: SectionHeaderView.identifier, for: indexPath) as! SectionHeaderView
        let s = collectionSections[indexPath.section]
        v.label.stringValue = s.title.isEmpty ? "" : "\(s.title)  (\(Format.count(s.range.count)))"
        return v
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard let i = itemIndex(for: indexPath) else { return nil }
        return data.url(i) as NSURL
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let path = proposedIndexPath.pointee as IndexPath
        dropTarget = nil
        if dropOperation.pointee == .on, let i = itemIndex(for: path), data.item(i).isFolder {
            dropTarget = data.item(i).url
            return dragOperation(for: draggingInfo, into: data.item(i).url)
        }
        guard let folder = model?.targetFolder else { return [] }
        dropTarget = folder
        return dragOperation(for: draggingInfo, into: folder)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard let folder = dropTarget else { return false }
        return performDrop(draggingInfo, into: folder)
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        referenceSizeForHeaderInSection section: Int) -> NSSize {
        let s = collectionSections[section]
        return s.title.isEmpty ? .zero : NSSize(width: collectionView.bounds.width, height: 28)
    }
}

// MARK: - Menus

extension FileListController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let m = model else { return }
        if menu === table.headerView?.menu {
            for c in FileListController.columns where c.id != "name" && c.id != "folder" {
                let hidden = Set(UserDefaults.standard.stringArray(forKey: Pref.hiddenColumns) ?? []).contains(c.id)
                let item = ActionMenuItem(c.title) { [weak self] in self?.toggleColumn(c.id) }
                item.state = hidden ? .off : .on
                menu.addItem(item)
            }
            return
        }
        // Right-clicking an unselected row selects it, as in Windows.
        let row = table.clickedRow
        if let i = itemIndex(forTableRow: row) {
            if !selectedItemIndexes.contains(i) { select(items: IndexSet(integer: i)) }
            MenuBuilder.addItemMenu(to: menu, model: m, controller: self)
        } else {
            if row < 0 { table.deselectAll(nil) }
            MenuBuilder.addBackgroundMenu(to: menu, model: m, controller: self)
        }
    }

    func menuForCollection(at point: NSPoint) -> NSMenu? {
        guard let m = model else { return nil }
        let menu = NSMenu()
        if let path = collection.indexPathForItem(at: point), let i = itemIndex(for: path) {
            if !selectedItemIndexes.contains(i) { select(items: IndexSet(integer: i)) }
            MenuBuilder.addItemMenu(to: menu, model: m, controller: self)
        } else {
            collection.deselectAll(nil)
            selectionChanged()
            MenuBuilder.addBackgroundMenu(to: menu, model: m, controller: self)
        }
        return menu
    }
}

// MARK: - Rename field delegate

extension FileListController: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === renameField else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            renameCancelled = true
            finishRename(commit: false)
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            finishRename(commit: true)
            return true
        }
        if selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:)) {
            finishRename(commit: true, move: selector == #selector(NSResponder.insertTab(_:)) ? 1 : -1)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === renameField else { return }
        finishRename(commit: !renameCancelled)
    }
}

// MARK: - Quick Look panel

extension FileListController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        min(model?.selectedRows.count ?? 0, 500)
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard let m = model else { return nil }
        let rows = Array(m.selectedRows.prefix(500))
        guard index < rows.count, rows[index] < m.listData.count else { return nil }
        // With the panel open, moving onto a file that's only in the cloud
        // shows its name instead of downloading it; only files agreed to
        // when the panel opened are downloaded.
        let item = m.listData.item(rows[index])
        if item.isCloudOnly && !quickLookAllowed.contains(item.url) {
            return CloudPlaceholder(title: FileItem.visible(item.name) + " — " + L("This file is only in the cloud."))
        }
        return item.url as NSURL
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // Arrow keys in the panel move the selection in the list.
        if event.type == .keyDown, [123, 124, 125, 126].contains(event.keyCode) {
            (usesTable ? table as NSView : collection).keyDown(with: event)
            return true
        }
        return false
    }
}

extension QLPreviewPanel {
    static var sharedIfVisible: QLPreviewPanel? {
        guard sharedPreviewPanelExists(), let p = shared(), p.isVisible else { return nil }
        return p
    }
}

// MARK: - Views

/// The details table. Forwards keys and clipboard commands to the controller.
final class FileTableView: NSTableView {
    weak var controller: FileListController?

    override func keyDown(with event: NSEvent) {
        if controller?.handleKey(event) == true { return }
        controller?.noteTypeSelect(event)
        super.keyDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        // Middle-click a folder: open it in a new tab.
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if let c = controller, let i = c.itemIndex(forTableRow: row), c.data.item(i).isFolder {
            c.openItem(at: i, newTab: true)
            return
        }
        super.otherMouseDown(with: event)
    }

    @objc func copy(_ sender: Any?) { if let m = controller?.model { FileActions.copy(m) } }
    @objc func cut(_ sender: Any?) { if let m = controller?.model { FileActions.cut(m) } }
    @objc func paste(_ sender: Any?) { if let m = controller?.model { FileActions.paste(model: m) } }
    @objc func delete(_ sender: Any?) { if let m = controller?.model { FileActions.trash(m.selectedURLs, model: m) } }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)): return selectedRow >= 0
        case #selector(paste(_:)): return controller?.model?.targetFolder != nil && AppModel.shared.canPaste
        default: return super.validateUserInterfaceItem(item)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = controller
        panel.delegate = controller
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

/// The icon views.
final class FileCollectionView: NSCollectionView {
    weak var controller: FileListController?

    override func keyDown(with event: NSEvent) {
        if controller?.handleKey(event) == true { return }
        controller?.noteTypeSelect(event)
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 {
            let p = convert(event.locationInWindow, from: nil)
            if let path = indexPathForItem(at: p), let i = controller?.itemIndex(for: path) {
                controller?.openItem(at: i, newTab: event.modifierFlags.contains(.command))
            }
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let c = controller, let path = indexPathForItem(at: p), let i = c.itemIndex(for: path), c.data.item(i).isFolder {
            c.openItem(at: i, newTab: true)
            return
        }
        super.otherMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.menuForCollection(at: convert(event.locationInWindow, from: nil))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = abs(newSize.width - frame.width) > 1
        super.setFrameSize(newSize)
        if changed, let c = controller, c.mode == .content { c.configureLayout() }
    }

    @objc func copy(_ sender: Any?) { if let m = controller?.model { FileActions.copy(m) } }
    @objc func cut(_ sender: Any?) { if let m = controller?.model { FileActions.cut(m) } }
    @objc func paste(_ sender: Any?) { if let m = controller?.model { FileActions.paste(model: m) } }
    @objc func delete(_ sender: Any?) { if let m = controller?.model { FileActions.trash(m.selectedURLs, model: m) } }

    override func selectAll(_ sender: Any?) { controller?.selectAll() }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = controller
        panel.delegate = controller
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

final class RenameField: NSTextField {
    override var acceptsFirstResponder: Bool { true }
}

final class NameCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("NameCell")

    init() {
        super.init(frame: .zero)
        identifier = NameCell.identifier
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        for v in [image, text] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            image.heightAnchor.constraint(equalToConstant: 16),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        imageView = image
        textField = text
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What VoiceOver reads for a name: the name, its tags, and whether it's
    /// only in the cloud (the dots and the cloud are pictures).
    static func accessibleName(_ name: String, item: FileItem) -> String {
        var parts = [name]
        if !item.tags.isEmpty { parts.append(TagUI.tagList(item.tags)) }
        if item.isCloudOnly { parts.append(L("Only in the cloud")) }
        return parts.joined(separator: ", ")
    }

    /// The name with its tag dots and, for a file only in the cloud, a
    /// cloud after it.
    static func badged(_ text: NSAttributedString, cloudOnly: Bool, tags: [FinderTag]) -> NSAttributedString {
        let symbol = cloudOnly ? NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: L("Only in the cloud")) : nil
        guard symbol != nil || !tags.isEmpty else { return text }
        let s = NSMutableAttributedString(attributedString: text)
        TagUI.appendDots(tags, to: s, fontSize: NSFont.systemFontSize)
        if let symbol {
            let attachment = NSTextAttachment()
            attachment.image = symbol.withSymbolConfiguration(.init(pointSize: NSFont.systemFontSize - 1, weight: .regular)
                .applying(.init(paletteColors: [.secondaryLabelColor])))
            s.append(NSAttributedString(string: " "))
            s.append(NSAttributedString(attachment: attachment))
        }
        // Shorten long names in the middle, as for any name, so the marks
        // stay in view and the row stays one line.
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        s.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: s.length))
        return s
    }

    /// The name, with each search word in bold so it's clear why it matched.
    /// With `wordStartsOnly`, only places where a word starts are bold,
    /// following the same rules as the search.
    static func text(_ name: String, bold terms: [String], wordStartsOnly: Bool, color: NSColor) -> NSAttributedString {
        let size = NSFont.systemFontSize
        let s = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: size),
                                                                     .foregroundColor: color])
        guard !terms.isEmpty else { return s }
        let ns = name as NSString
        let bold = NSFont.boldSystemFont(ofSize: size)
        for term in terms {
            var from = 0
            while from < ns.length {
                let r = ns.range(of: term, options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                                 range: NSRange(location: from, length: ns.length - from))
                if r.location == NSNotFound || r.length == 0 { break }
                if !wordStartsOnly || isWordStart(ns, r.location) {
                    s.addAttribute(.font, value: bold, range: r)
                }
                from = r.location + r.length
            }
        }
        return s
    }

    private static func isWordStart(_ s: NSString, _ i: Int) -> Bool {
        guard i > 0 else { return true }
        let prev = s.character(at: i - 1), cur = s.character(at: i)
        func isDigit(_ c: unichar) -> Bool { c >= 48 && c <= 57 }
        func isLower(_ c: unichar) -> Bool { c >= 97 && c <= 122 }
        func isUpper(_ c: unichar) -> Bool { c >= 65 && c <= 90 }
        if prev >= 0x80 || cur >= 0x80 { return true }                 // no spaces between words
        if !(isDigit(prev) || isLower(prev) || isUpper(prev)) { return true }
        if isDigit(prev) != isDigit(cur) { return true }                // "report2024"
        return isLower(prev) && isUpper(cur)                           // camelCase
    }
}

final class TextCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TextCell")

    init() {
        super.init(frame: .zero)
        identifier = TextCell.identifier
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textField = text
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class GroupHeaderCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("GroupHeaderCell")

    init() {
        super.init(frame: .zero)
        identifier = GroupHeaderCell.identifier
        let text = NSTextField(labelWithString: "")
        text.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        text.textColor = .controlAccentColor
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textField = text
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class SectionHeaderView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("SectionHeaderView")
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        label.textColor = .controlAccentColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// One item in the icon views. Lays itself out per view mode.
final class FileIconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileIconItem")
    let iconView = NSImageView()
    let nameLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    let extraLabel = NSTextField(labelWithString: "")
    private(set) var representedURL: URL?
    private var mode: ViewMode = .large

    static func itemSize(for mode: ViewMode, availableWidth: CGFloat) -> NSSize {
        switch mode {
        case .extraLarge: return NSSize(width: 220, height: 244)
        case .large: return NSSize(width: 124, height: 140)
        case .medium: return NSSize(width: 92, height: 100)
        case .small: return NSSize(width: 220, height: 22)
        case .list: return NSSize(width: 240, height: 22)
        case .tiles: return NSSize(width: 280, height: 66)
        case .content: return NSSize(width: max(availableWidth - 4, 300), height: 50)
        case .details, .columns: return NSSize(width: 200, height: 22)
        }
    }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        iconView.imageScaling = .scaleProportionallyUpOrDown
        for l in [nameLabel, detailLabel, extraLabel] {
            l.lineBreakMode = .byTruncatingMiddle
            l.cell?.truncatesLastVisibleLine = true
        }
        detailLabel.textColor = .secondaryLabelColor
        extraLabel.textColor = .secondaryLabelColor
        detailLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        extraLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for v in [iconView, nameLabel, detailLabel, extraLabel] as [NSView] { view.addSubview(v) }
    }

    var labelFrame: NSRect { nameLabel.frame }

    func configure(item: FileItem, mode: ViewMode, image: NSImage, showExtensions: Bool, dimmed: Bool) {
        self.mode = mode
        representedURL = item.url
        iconView.image = image
        // Tag dots, and a cloud mark for files that are only in the cloud.
        let label = NSMutableAttributedString(string: item.displayName(showExtensions: showExtensions) + (item.isCloudOnly ? " \u{2601}\u{FE0E}" : ""),
                                              attributes: [.font: nameLabel.font ?? .systemFont(ofSize: NSFont.systemFontSize),
                                                           .foregroundColor: item.isMissing ? NSColor.tertiaryLabelColor : .labelColor])
        TagUI.appendDots(item.tags, to: label, fontSize: nameLabel.font?.pointSize ?? NSFont.systemFontSize)
        // The text's own style wins over the label's, so it follows the new
        // mode here (layoutForMode below sets the label for it too).
        let iconGrid = [ViewMode.extraLarge, .large, .medium].contains(mode)
        let style = NSMutableParagraphStyle()
        style.alignment = iconGrid ? .center : .left
        style.lineBreakMode = iconGrid ? .byWordWrapping : .byTruncatingMiddle
        label.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: label.length))
        nameLabel.attributedStringValue = label
        nameLabel.setAccessibilityLabel(NameCell.accessibleName(item.displayName(showExtensions: showExtensions), item: item))
        switch mode {
        case .tiles:
            detailLabel.stringValue = item.kind
            extraLabel.stringValue = item.isFolder ? "" : Format.size(item.size)
        case .content:
            detailLabel.stringValue = item.isFolder ? L("Folder") : "\(item.kind) · \(Format.size(item.size))"
            extraLabel.stringValue = L("Modified %@", Format.date(item.modified))
            view.toolTip = FileItem.visible(item.url.path)
        default:
            detailLabel.stringValue = ""
            extraLabel.stringValue = ""
            view.toolTip = FileItem.visible(item.name)
        }
        view.alphaValue = dimmed ? 0.5 : 1
        view.needsLayout = true
        layoutForMode()
        updateSelection()
    }

    override var isSelected: Bool { didSet { updateSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    private func updateSelection() {
        let on = isSelected || highlightState == .forSelection
        view.layer?.backgroundColor = on ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor : nil
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutForMode()
    }

    private func layoutForMode() {
        let b = view.bounds
        let icon = mode.iconSize
        switch mode {
        case .extraLarge, .large, .medium:
            iconView.frame = NSRect(x: (b.width - icon) / 2, y: b.height - icon - 4, width: icon, height: icon)
            nameLabel.alignment = .center
            nameLabel.maximumNumberOfLines = 2
            nameLabel.lineBreakMode = .byWordWrapping
            nameLabel.frame = NSRect(x: 2, y: 2, width: b.width - 4, height: max(b.height - icon - 10, 16))
            detailLabel.isHidden = true
            extraLabel.isHidden = true
        case .small, .list, .details, .columns:
            iconView.frame = NSRect(x: 4, y: (b.height - 16) / 2, width: 16, height: 16)
            nameLabel.alignment = .left
            nameLabel.maximumNumberOfLines = 1
            nameLabel.lineBreakMode = .byTruncatingMiddle
            nameLabel.frame = NSRect(x: 26, y: (b.height - 17) / 2, width: b.width - 30, height: 17)
            detailLabel.isHidden = true
            extraLabel.isHidden = true
        case .tiles:
            iconView.frame = NSRect(x: 6, y: (b.height - icon) / 2, width: icon, height: icon)
            let x = icon + 14
            nameLabel.alignment = .left
            nameLabel.maximumNumberOfLines = 1
            nameLabel.lineBreakMode = .byTruncatingMiddle
            nameLabel.frame = NSRect(x: x, y: b.height - 24, width: b.width - x - 4, height: 17)
            detailLabel.frame = NSRect(x: x, y: b.height - 41, width: b.width - x - 4, height: 15)
            extraLabel.frame = NSRect(x: x, y: b.height - 57, width: b.width - x - 4, height: 15)
            detailLabel.isHidden = false
            extraLabel.isHidden = false
        case .content:
            iconView.frame = NSRect(x: 8, y: (b.height - icon) / 2, width: icon, height: icon)
            let x = icon + 18
            nameLabel.alignment = .left
            nameLabel.maximumNumberOfLines = 1
            nameLabel.lineBreakMode = .byTruncatingMiddle
            let right: CGFloat = 220
            nameLabel.frame = NSRect(x: x, y: b.height - 24, width: b.width - x - right, height: 17)
            detailLabel.frame = NSRect(x: x, y: 6, width: b.width - x - right, height: 15)
            extraLabel.frame = NSRect(x: b.width - right + 8, y: (b.height - 15) / 2, width: right - 16, height: 15)
            extraLabel.alignment = .right
            detailLabel.isHidden = false
            extraLabel.isHidden = false
        }
    }
}

/// An NSMenuItem that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
         handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        keyEquivalentModifierMask = modifiers
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

/// What Quick Look shows for a file that's only in the cloud: its name, and
/// nothing that would download it.
final class CloudPlaceholder: NSObject, QLPreviewItem {
    let title: String
    init(title: String) { self.title = title }
    var previewItemURL: URL! { nil }
    var previewItemTitle: String! { title }
}
