import AppKit
import ExplorerCore
import SwiftUI

/// A command in the menu bar, as the jump-to-folder finder lists it.
struct MenuCommand: Hashable {
    let title: String
    /// The menus it's in, such as "View › Sort By".
    let menu: String
    /// The same without the app menu's name, for matching: every command
    /// there would otherwise match the app's name.
    let matchMenu: String
    /// The title and menus in English, when the app is in another language,
    /// so "tags" finds 標籤 too.
    let englishTitle: String
    let englishMenu: String
    let shortcut: String
    let enabled: Bool
    /// Where it sits in the menu bar, to find it again when it runs.
    let path: [Int]
}

/// Reads and runs the menu bar's commands, so the finder always matches
/// the menus, in the app's language, with no second list to keep up to date.
@MainActor
enum MenuCommands {
    /// The finder's own menu item, left out of its list.
    static var finderTitle: String { L("Jump to Folder or Command…") }

    /// Every command in the menu bar, in menu order. Leaves out the
    /// Services menu, the list of open windows and the finder itself.
    static func all() -> [MenuCommand] {
        guard let main = NSApp.mainMenu else { return [] }
        var out: [MenuCommand] = []
        for (i, top) in main.items.enumerated() {
            guard let sub = top.submenu else { continue }
            let name = top.title.isEmpty ? sub.title : top.title
            collect(sub, path: [i], names: [name], skipFirst: i == 0, into: &out)
        }
        return out
    }

    private static func collect(_ menu: NSMenu, path: [Int], names: [String], skipFirst: Bool,
                                into out: inout [MenuCommand]) {
        if menu === NSApp.servicesMenu { return }
        menu.update()
        for (j, item) in menu.items.enumerated() {
            if item.isSeparatorItem || item.isHidden || item.view != nil || item.title.isEmpty { continue }
            if item.title == finderTitle { continue }
            // The Window menu's list of open windows.
            if item.action == #selector(NSWindow.makeKeyAndOrderFront(_:)) { continue }
            if let sub = item.submenu {
                collect(sub, path: path + [j], names: names + [item.title], skipFirst: skipFirst, into: &out)
                continue
            }
            let m = item.keyEquivalentModifierMask
            let shortcut = item.keyEquivalent.isEmpty ? "" :
                Palette.shortcutLabel(key: item.keyEquivalent, control: m.contains(.control), option: m.contains(.option),
                                      shift: m.contains(.shift), command: m.contains(.command))
            let matchNames = Array(names.dropFirst(skipFirst ? 1 : 0))
            out.append(MenuCommand(title: item.title, menu: names.joined(separator: " › "),
                                   matchMenu: matchNames.joined(separator: " "),
                                   englishTitle: Loc.english(for: item.title) ?? item.title,
                                   englishMenu: matchNames.map { Loc.english(for: $0) ?? $0 }.joined(separator: " "),
                                   shortcut: shortcut,
                                   enabled: item.isEnabled, path: path + [j]))
        }
    }

    /// Runs a command, as if it were chosen from its menu. False if it's
    /// gone or can't be used right now.
    @discardableResult
    static func run(_ c: MenuCommand) -> Bool {
        guard let (menu, index) = locate(c) else { return false }
        menu.update()
        guard menu.items[index].isEnabled else { return false }
        FileActions.askBeforeTrash = true
        defer { FileActions.askBeforeTrash = false }
        menu.performActionForItem(at: index)
        return true
    }

    /// The command where it was when the list was read, or, if the menus
    /// changed since, the item with the same title in the same menu.
    private static func locate(_ c: MenuCommand) -> (NSMenu, Int)? {
        if let found = item(at: c.path), found.0.items[found.1].title == c.title { return found }
        guard let again = all().first(where: { $0.title == c.title && $0.menu == c.menu }) else { return nil }
        return item(at: again.path)
    }

    private static func item(at path: [Int]) -> (NSMenu, Int)? {
        guard var menu = NSApp.mainMenu, let last = path.last else { return nil }
        for k in path.dropLast() {
            guard k < menu.items.count, let sub = menu.items[k].submenu else { return nil }
            menu = sub
        }
        return last < menu.items.count ? (menu, last) : nil
    }
}

/// What a row in the finder does.
enum JumpTarget: Hashable {
    case folder(URL)
    case command(MenuCommand)
}

struct JumpRow: Identifiable, Hashable {
    /// Stays the same for the same folder or command as the list changes,
    /// so each row redraws with its own contents.
    let id: String
    /// Where it is in the list.
    let index: Int
    let target: JumpTarget
    let title: String
    let detail: String
    let shortcut: String
    let enabled: Bool
}

/// The state of one open finder: what's typed and what matches.
@MainActor @Observable
final class JumpPaletteModel: Identifiable {
    let id = UUID()
    var query = "" {
        didSet { if query != oldValue { refresh(keepSelection: false) } }
    }
    private(set) var rows: [JumpRow] = []
    /// The first `folderCount` rows are folders; the rest are commands.
    private(set) var folderCount = 0
    var selected = 0
    private(set) var isSearching = false
    /// Return was pressed before the folders arrived: pick the top row as
    /// soon as they do, rather than whatever was on top a moment before.
    @ObservationIgnored private var pickWhenReady: ((JumpRow) -> Void)?

    @ObservationIgnored private let commands: [MenuCommand]
    @ObservationIgnored private let places: [URL]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var flag: CancellationFlag?

    /// Folders to offer before anything is typed: where this window has been,
    /// then the sidebar's.
    init(recent: [URL]) {
        commands = MenuCommands.all()
        var list: [URL] = []
        var seen = Set<String>()
        let sidebar = [AppModel.home] + AppModel.standardFolders + AppModel.shared.pinned
            + [URL(fileURLWithPath: "/Applications")] + AppModel.shared.volumes
        for u in recent.prefix(6) + sidebar {
            let p = u.standardizedFileURL.path
            if seen.insert(p).inserted { list.append(URL(fileURLWithPath: p)) }
        }
        places = list
        refresh(keepSelection: false)
    }

    deinit { flag?.cancel() }

    func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        selected = max(0, min(rows.count - 1, selected + delta))
    }

    var selectedRow: JumpRow? { rows.indices.contains(selected) ? rows[selected] : nil }

    /// Picks the selected row, or, if folders are still coming and the top
    /// row is selected, the top row once they're in.
    func pick(_ action: @escaping (JumpRow) -> Void) {
        if isSearching && selected == 0 {
            pickWhenReady = action
        } else if let row = selectedRow {
            action(row)
        }
    }

    // MARK: - Matching

    private func refresh(keepSelection: Bool) {
        generation += 1
        flag?.cancel()
        flag = nil
        isSearching = false
        pickWhenReady = nil
        // "> sort" lists only commands, as in many code editors.
        let commandsOnly = query.trimmingCharacters(in: .whitespaces).hasPrefix(">")
        let text = commandsOnly ? String(query.trimmingCharacters(in: .whitespaces).dropFirst()) : query
        let words = Palette.words(text)

        var cmds = commands
        if !words.isEmpty {
            cmds = commands.enumerated().compactMap { (i: Int, c: MenuCommand) -> (MenuCommand, Int, Int)? in
                JumpPaletteModel.score(c, words).map { (c, $0, i) }
            }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
            .map(\.0)
        }

        let typed = Palette.typedPath(text)
        var placeList = places
        if commandsOnly {
            placeList = []
        } else if !words.isEmpty {
            placeList = typed != nil ? [] : places.enumerated().compactMap { i, u in
                Palette.score(words, title: FileItem.displayName(u)).map { (u, $0, i) }
            }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
            .map(\.0)
        }
        show(folders: placeList, commands: cmds, keepSelection: keepSelection)
        guard !words.isEmpty, !commandsOnly else { return }

        // Folders from the index (or, for a typed path, from the disk), off
        // the main thread. A newer keystroke cancels this one.
        let gen = generation
        let flag = CancellationFlag()
        self.flag = flag
        isSearching = true
        let q = text
        let service = AppModel.shared.indexService
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard !flag.isCancelled else { return }
            let found = JumpPaletteModel.findFolders(q, typed: typed, service: service, cancel: flag)
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                self.isSearching = false
                self.show(folders: placeList + found.map { URL(fileURLWithPath: $0) }, commands: cmds, keepSelection: true)
                if let pick = self.pickWhenReady {
                    self.pickWhenReady = nil
                    if let row = self.selectedRow { pick(row) }
                }
            }
        }
    }

    private func show(folders: [URL], commands cmds: [MenuCommand], keepSelection: Bool) {
        let before = keepSelection ? selectedRow?.target : nil
        var out: [JumpRow] = []
        var seen = Set<String>()
        for u in folders where seen.insert(u.path).inserted {
            let parent = u.deletingLastPathComponent().path
            out.append(JumpRow(id: "f" + u.path, index: out.count, target: .folder(u), title: FileItem.displayName(u),
                               detail: u.path == "/" ? "" : FileItem.visible((parent as NSString).abbreviatingWithTildeInPath),
                               shortcut: "", enabled: true))
        }
        folderCount = out.count
        for c in cmds {
            out.append(JumpRow(id: "c" + c.path.map(String.init).joined(separator: "."), index: out.count,
                               target: .command(c), title: c.title, detail: c.menu,
                               shortcut: c.shortcut, enabled: c.enabled))
        }
        rows = out
        if let before, let i = out.firstIndex(where: { $0.target == before }), selected != 0 {
            selected = i
        } else {
            selected = 0
        }
    }

    /// How well a command matches, by its shown title or its English one.
    static func score(_ c: MenuCommand, _ words: [String]) -> Int? {
        let shown: Int? = Palette.score(words, title: c.title, context: c.matchMenu)
        guard c.englishTitle != c.title || c.englishMenu != c.matchMenu else { return shown }
        let english: Int? = Palette.score(words, title: c.englishTitle, context: c.englishMenu)
        switch (shown, english) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }

    nonisolated static func findFolders(_ query: String, typed: String?, service: IndexService,
                                        cancel: CancellationFlag) -> [String] {
        if let typed { return listTyped(typed) }
        guard let q = Palette.folderQuery(query) else { return [] }
        var options = SearchOptions()
        options.includeHidden = false
        options.includeSystem = false
        guard let result = service.search(q, options: options, cancel: cancel), !cancel.isCancelled else { return [] }
        var found: [(name: String, path: String)] = []
        for row in 0..<min(result.count, 400) {
            let info = result.info(at: row)
            if !info.isDeleted { found.append((info.name, info.path)) }
        }
        return Palette.rankFolders(found, query: query, limit: 40)
    }

    /// For a typed path: the folder itself if it exists, then the folders
    /// next to it whose names start with the last part, as a shell
    /// completes a path.
    nonisolated static func listTyped(_ typed: String) -> [String] {
        let fm = FileManager.default
        func isFolder(_ p: String) -> Bool {
            let v = try? URL(fileURLWithPath: p).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return v?.isDirectory == true && v?.isPackage != true
        }
        let std = (typed as NSString).standardizingPath
        var out: [String] = []
        if isFolder(std) { out.append(std) }
        let endsInSlash = typed.hasSuffix("/")
        let parent = endsInSlash ? std : (std as NSString).deletingLastPathComponent
        let prefix = endsInSlash ? "" : Palette.fold((std as NSString).lastPathComponent)
        guard let names = try? fm.contentsOfDirectory(atPath: parent) else { return out }
        for n in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            if n.hasPrefix(".") && !prefix.hasPrefix(".") { continue }
            guard Palette.fold(n).hasPrefix(prefix) else { continue }
            let p = (parent as NSString).appendingPathComponent(n)
            if p != std && isFolder(p) { out.append(p) }
            if out.count >= 40 { break }
        }
        return out
    }
}

// MARK: - Window

struct JumpPaletteView: View {
    @Bindable var palette: JumpPaletteModel
    let onPick: (JumpTarget) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                PaletteField(text: $palette.query, placeholder: L("Folder name, or > for commands"),
                             onMove: { palette.move($0) }, onSubmit: pickSelected, onCancel: onClose)
                if palette.isSearching { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if palette.rows.isEmpty {
                Text(palette.isSearching ? L("Searching…") : L("No folders or commands match."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if palette.folderCount > 0 {
                                header(L("Folders"))
                                ForEach(palette.rows[0..<palette.folderCount]) { rowView($0) }
                            }
                            if palette.rows.count > palette.folderCount {
                                header(L("Commands"))
                                ForEach(palette.rows[palette.folderCount...]) { rowView($0) }
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                    }
                    .onChange(of: palette.selected) { _, _ in
                        if let row = palette.selectedRow { proxy.scrollTo(row.id) }
                    }
                }
            }
        }
        .frame(width: 640, height: 460)
    }

    private func header(_ s: String) -> some View {
        Text(s)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 3)
    }

    private func rowView(_ row: JumpRow) -> some View {
        let on = row.index == palette.selected
        return HStack(spacing: 10) {
            icon(row)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).lineLimit(1)
                if !row.detail.isEmpty {
                    Text(row.detail)
                        .font(.caption)
                        .foregroundStyle(on ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 12)
            if !row.shortcut.isEmpty {
                Text(row.shortcut)
                    .font(.system(.body, design: .rounded))
                    .foregroundStyle(on ? AnyShapeStyle(.white.opacity(0.9)) : AnyShapeStyle(.secondary))
            }
        }
        .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .opacity(row.enabled ? 1 : 0.45)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor : .clear))
        .contentShape(Rectangle())
        .onTapGesture {
            // A click means this row, even while folders are still coming.
            palette.selected = row.index
            if row.enabled { onPick(row.target) } else { NSSound.beep() }
        }
        .help(row.enabled ? "" : L("Not available right now"))
        .id(row.id)
    }

    @ViewBuilder private func icon(_ row: JumpRow) -> some View {
        switch row.target {
        case let .folder(u):
            Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable()
        case .command:
            Image(systemName: "command").foregroundStyle(.secondary)
        }
    }

    private func pickSelected() {
        palette.pick { row in
            guard row.enabled else { NSSound.beep(); return }
            onPick(row.target)
        }
    }
}

/// The finder's text field. Up and Down move through the list while typing,
/// Return picks, and Esc closes.
private struct PaletteField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.placeholderString = placeholder
        f.font = .systemFont(ofSize: 17)
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.cell?.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.delegate = context.coordinator
        f.setAccessibilityLabel(placeholder)
        DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PaletteField
        init(_ p: PaletteField) { parent = p }

        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            parent.text = f.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): parent.onMove(-8)
            case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): parent.onMove(8)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}
