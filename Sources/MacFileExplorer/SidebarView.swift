import AppKit
import ExplorerCore
import SwiftUI

/// The navigation pane: Quick access, This Mac (with a folder tree),
/// drives, iCloud Drive and the Trash.
struct SidebarView: View {
    let model: ExplorerModel
    private var app: AppModel { AppModel.shared }

    private var selection: Binding<Location?> {
        Binding(get: { model.isSearching ? nil : model.location },
                set: { if let l = $0, l != model.location || model.isSearching { model.navigate(to: l) } })
    }

    var body: some View {
        List(selection: selection) {
            Section("Quick access") {
                SidebarRow(url: AppModel.home, model: model)
                ForEach(AppModel.standardFolders, id: \.self) { SidebarRow(url: $0, model: model) }
                ForEach(app.pinned, id: \.self) { url in
                    SidebarRow(url: url, model: model, pinned: true)
                }
                .onMove { app.movePinned(from: $0, to: $1) }
            }
            if !app.savedSearches.isEmpty {
                Section("Saved searches") {
                    ForEach(app.savedSearches) { s in
                        Button { model.useSearch(s.query) } label: {
                            Label(s.name, systemImage: "magnifyingglass").lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help(s.query)
                        .contextMenu {
                            Button("Run Search") { model.useSearch(s.query) }
                            Button("Remove from Sidebar") { app.removeSavedSearch(s) }
                        }
                    }
                    .onMove { app.moveSavedSearches(from: $0, to: $1) }
                }
            }
            if let icloud = AppModel.iCloudDrive {
                Section("iCloud") {
                    SidebarRow(url: icloud, model: model, title: "iCloud Drive")
                }
            }
            Section("This Mac") {
                Label("This Mac", systemImage: "desktopcomputer").tag(Location.thisMac)
                FolderTreeRow(url: URL(fileURLWithPath: "/"), model: model, title: FileItem.displayName(URL(fileURLWithPath: "/")))
                FolderTreeRow(url: AppModel.home, model: model)
                SidebarRow(url: URL(fileURLWithPath: "/Applications"), model: model)
            }
            let external = app.volumes.filter { $0.path != "/" }
            if !external.isEmpty {
                Section("Drives") {
                    ForEach(external, id: \.self) { v in
                        FolderTreeRow(url: v, model: model, title: FileItem.displayName(v))
                    }
                }
            }
            Section {
                SidebarRow(url: AppModel.trash, model: model, title: "Trash")
            }
        }
        .listStyle(.sidebar)
    }
}

/// One folder in the sidebar. Files dropped on it move there (copy with Option
/// or across drives); right-click for more.
struct SidebarRow: View {
    let url: URL
    let model: ExplorerModel
    var title: String?
    var pinned = false
    @ViewState private var isTargeted = false

    var body: some View {
        Label {
            Text(title ?? FileItem.displayName(url)).lineLimit(1)
        } icon: {
            Image(nsImage: IconCache.pathIcon(url.path)).resizable().frame(width: 16, height: 16)
        }
        .tag(Location.folder(url.standardizedFileURL))
        .listRowBackground(isTargeted ? RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.3)) : nil)
        .dropDestination(for: URL.self) { urls, _ in
            SidebarDrop.perform(urls, into: url, model: model)
        } isTargeted: { isTargeted = $0 }
        .contextMenu { SidebarMenu(url: url, model: model, pinned: pinned) }
        .help(url.path)
    }
}

/// A folder that expands to show the folders inside it, loaded on demand.
struct FolderTreeRow: View {
    let url: URL
    let model: ExplorerModel
    var title: String?
    @ViewState private var expanded = false
    @ViewState private var children: [URL]?
    @ViewState private var isTargeted = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if let children {
                ForEach(children, id: \.self) { FolderTreeRow(url: $0, model: model) }
            }
        } label: {
            Label {
                Text(title ?? FileItem.displayName(url)).lineLimit(1)
            } icon: {
                Image(nsImage: IconCache.pathIcon(url.path)).resizable().frame(width: 16, height: 16)
            }
            .tag(Location.folder(url.standardizedFileURL))
            .dropDestination(for: URL.self) { urls, _ in
                SidebarDrop.perform(urls, into: url, model: model)
            } isTargeted: { isTargeted = $0 }
            .contextMenu { SidebarMenu(url: url, model: model, pinned: AppModel.shared.isPinned(url)) }
            .help(url.path)
        }
        .listRowBackground(isTargeted ? RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.3)) : nil)
        .onChange(of: expanded) { _, open in
            if open && children == nil {
                let u = url, hidden = model.showHidden
                Task.detached(priority: .userInitiated) {
                    let subs = FolderLoader.subfolders(of: u, showHidden: hidden)
                    await MainActor.run { children = Array(subs.prefix(1000)) }
                }
            }
        }
    }
}

@MainActor
enum SidebarDrop {
    static func perform(_ urls: [URL], into folder: URL, model: ExplorerModel) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return false }
        if folder.standardizedFileURL == AppModel.trash.standardizedFileURL {
            FileActions.trash(files, model: model)
            return true
        }
        let copy = NSEvent.modifierFlags.contains(.option) || !files.allSatisfy { sameVolume($0, folder) }
        AppModel.shared.operations.transfer(files, to: folder, move: !copy, undo: model.undoManager) { _ in
            model.reload()
        }
        return true
    }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let ka = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let kb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let ka, let kb else { return false }
        return ka.isEqual(kb)
    }
}

struct SidebarMenu: View {
    let url: URL
    let model: ExplorerModel
    let pinned: Bool
    private var app: AppModel { AppModel.shared }

    var body: some View {
        Button("Open") { model.navigate(to: url) }
        Button("Open in New Tab") { TabCoordinator.openTab(path: url.path, from: model.window) }
        Button("Open in New Window") { TabCoordinator.openWindow(path: url.path) }
        Divider()
        if pinned || app.isPinned(url) {
            Button("Unpin from Quick Access") { app.unpin(url) }
        } else if !AppModel.standardFolders.contains(url) && url != AppModel.home {
            Button("Pin to Quick Access") { app.pin(url) }
        }
        Button("Copy as Path") { FileActions.copyPaths([url]) }
        Button("Open in Terminal") { FileActions.openInTerminal(url) }
        Button("Show in Finder") { FileActions.revealInFinder([url]) }
        if url.standardizedFileURL == AppModel.trash.standardizedFileURL {
            Divider()
            Button("Empty Trash…") { emptyTrash() }
        }
        if isEjectable(url) {
            Divider()
            Button("Eject") { eject(url) }
        }
        Divider()
        Button("Properties") { model.propertiesTarget = .init(urls: [url]) }
    }

    private func isEjectable(_ url: URL) -> Bool {
        guard url.path.hasPrefix("/Volumes/") else { return false }
        let v = try? url.resourceValues(forKeys: [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeURLKey])
        return v?.volume?.standardizedFileURL == url.standardizedFileURL && (v?.volumeIsEjectable == true || v?.volumeIsRemovable == true)
    }

    private func eject(_ url: URL) {
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            if model.currentFolder?.path.hasPrefix(url.path) == true { model.navigate(to: .thisMac) }
        } catch {
            FileActions.alert("“\(FileItem.displayName(url))” couldn't be ejected.", info: FileActions.explain(error), window: model.window)
        }
    }

    /// Erases the Trash on this Mac's disk and on other drives, after asking.
    /// Cancel is the default button, so Return never erases anything.
    private func emptyTrash() {
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = "Permanently erase the items in the Trash?"
        a.informativeText = "You can't undo this."
        let erase = a.addButton(withTitle: "Empty Trash")
        erase.hasDestructiveAction = true
        let cancel = a.addButton(withTitle: "Cancel")
        erase.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        guard a.runModal() == .alertFirstButtonReturn else { return }

        // Each drive keeps its own Trash, in .Trashes/<user ID>.
        var trashes = [AppModel.trash]
        for v in AppModel.shared.volumes where v.path != "/" {
            trashes.append(v.appendingPathComponent(".Trashes/\(getuid())"))
        }
        var unreadable = false
        var failed = 0
        for (i, trash) in trashes.enumerated() {
            guard let items = try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) else {
                if i == 0 { unreadable = true }
                continue
            }
            for item in items {
                do { try FileManager.default.removeItem(at: item) } catch { failed += 1 }
            }
        }
        // "Undo Move to Trash" can't work once the Trash is empty.
        model.undoManager?.removeAllActions()
        if unreadable {
            FileActions.alert("The Trash couldn't be read.",
                              info: "macOS protects the Trash. Allow Full Disk Access in Settings, or empty the Trash in Finder.",
                              window: model.window)
        } else if failed > 0 {
            FileActions.alert("\(Format.items(failed)) couldn't be erased.",
                              info: "Some items may be in use or protected. Try emptying the Trash in Finder.", window: model.window)
        }
        model.reload()
    }
}

// MARK: - This Mac

/// The start page: your folders, then your drives with how full they are.
struct ThisMacView: View {
    let model: ExplorerModel
    private var app: AppModel { AppModel.shared }
    @ViewState private var selected: URL?

    private let columns = [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 12, alignment: .leading)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SearchHint(model: model)
                Text("Folders").font(.headline)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach([AppModel.home] + AppModel.standardFolders + [URL(fileURLWithPath: "/Applications")], id: \.self) { url in
                        ThisMacTile(url: url, selected: selected == url, subtitle: nil, capacity: nil)
                            .onTapGesture(count: 2) { model.navigate(to: url) }
                            .onTapGesture { selected = url }
                            .contextMenu { SidebarMenu(url: url, model: model, pinned: app.isPinned(url)) }
                    }
                }
                Text("Drives").font(.headline)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(app.volumes, id: \.self) { v in
                        let info = VolumeInfo(v)
                        ThisMacTile(url: v, selected: selected == v, subtitle: info.subtitle, capacity: info.fraction)
                            .onTapGesture(count: 2) { model.navigate(to: v) }
                            .onTapGesture { selected = v }
                            .contextMenu { SidebarMenu(url: v, model: model, pinned: false) }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

struct SearchHint: View {
    let model: ExplorerModel
    private var app: AppModel { AppModel.shared }

    @AppStorage(Pref.hideAccessReminder) private var reminderHidden = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "magnifyingglass.circle.fill").font(.system(size: 34)).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text("Find any file on this Mac").font(.title3.bold())
                Text("Type a word from a file's name in the search box (⌘F). Results appear as you type and show the folder each file is in. Try ext:pdf, kind:image, size:>100mb or dm:thisweek.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // The reminder bar above says this while it's showing.
                if !app.hasFullDiskAccess && (reminderHidden || app.accessReminderSnoozed) {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill").foregroundStyle(.orange)
                        Text("Some protected folders, such as Mail and Messages data, aren't searched yet.")
                        Button("Allow Full Disk Access…") { AppModel.openFullDiskAccessSettings() }
                            .buttonStyle(.link)
                    }
                    .font(.callout)
                    .padding(.top, 2)
                }
            }
            Spacer()
            Button("Search") { model.focusSearch() }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
    }
}

struct VolumeInfo {
    let subtitle: String
    let fraction: Double?

    init(_ url: URL) {
        let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                                  .volumeAvailableCapacityKey])
        let total = Int64(v?.volumeTotalCapacity ?? 0)
        var free = v?.volumeAvailableCapacityForImportantUsage ?? 0
        if free == 0 { free = Int64(v?.volumeAvailableCapacity ?? 0) }
        if total > 0 {
            subtitle = "\(Format.size(free)) free of \(Format.size(total))"
            fraction = min(1, max(0, Double(total - free) / Double(total)))
        } else {
            subtitle = ""
            fraction = nil
        }
    }
}

struct ThisMacTile: View {
    let url: URL
    let selected: Bool
    let subtitle: String?
    let capacity: Double?

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.pathIcon(url.path)).resizable().frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(FileItem.displayName(url)).lineLimit(1)
                if let capacity {
                    ProgressView(value: capacity)
                        .tint(capacity > 0.9 ? .red : .accentColor)
                        .frame(maxWidth: 180)
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor.opacity(0.18) : Color.clear))
        .contentShape(Rectangle())
        .help(url.path)
    }
}
