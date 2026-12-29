import AppKit
import ExplorerCore
import SwiftUI

/// The Properties window (Windows: Alt+Enter; here ⌘I).
struct PropertiesView: View {
    let urls: [URL]
    @Environment(\.dismiss) private var dismiss
    @ViewState private var totals = FolderTotals()
    @ViewState private var hidden = false
    @ViewState private var locked = false
    @ViewState private var loadedFlags = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    header
                    Divider()
                    if urls.count == 1 { single(urls[0]) } else { multiple }
                }
                .padding(18)
            }
            Divider()
            HStack {
                if urls.count == 1 {
                    Button(L("Show in Finder")) { FileActions.revealInFinder(urls) }
                }
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 440, height: 520)
        .task { await computeTotals() }
        .onAppear(perform: loadFlags)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: urls.count == 1 ? IconCache.pathIcon(urls[0].path) : NSImage(named: NSImage.multipleDocumentsName)!)
                .resizable().frame(width: 48, height: 48)
            VStack(alignment: .leading) {
                Text(urls.count == 1 ? FileItem.visible(urls[0].lastPathComponent) : "\(Format.items(urls.count))")
                    .font(.title3.bold())
                    .textSelection(.enabled)
                    .lineLimit(2)
                if urls.count == 1 {
                    Text(kind(urls[0])).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func single(_ url: URL) -> some View {
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .contentAccessDateKey,
                                                  .isDirectoryKey, .isPackageKey, .fileSizeKey, .totalFileAllocatedSizeKey])
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
            row(L("Location"), FileItem.visible((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath))
            row(L("Size"), sizeText)
            row(L("Size on disk"), Format.size(totals.allocated) + (totals.done ? "" : "…"))
            let tags = FinderTags.read(path: url.path)
            if !tags.isEmpty { row(L("Tags"), tags.map { FileItem.visible($0.name) }.joined(separator: ", ")) }
            if v?.isDirectory == true && v?.isPackage != true {
                row(L("Contains"), L("%@, %@", Lp("%@ file", "%@ files", totals.files, Format.count(totals.files)),
                                      Lp("%@ folder", "%@ folders", totals.folders, Format.count(totals.folders))) + (totals.done ? "" : "…"))
            }
            Divider().gridCellUnsizedAxes(.horizontal)
            row(L("Created"), Format.date(v?.creationDate))
            row(L("Modified"), Format.date(v?.contentModificationDate))
            row(L("Accessed"), Format.date(v?.contentAccessDate))
            Divider().gridCellUnsizedAxes(.horizontal)
            if v?.isDirectory != true || v?.isPackage == true, let app = NSWorkspace.shared.urlForApplication(toOpen: url) {
                row(L("Opens with"), FileManager.default.displayName(atPath: app.path))
            }
            row(L("Owner"), (attrs[.ownerAccountName] as? String) ?? "")
            row(L("Group"), (attrs[.groupOwnerAccountName] as? String) ?? "")
            row(L("Permissions"), permissions(attrs))
            GridRow {
                Text(L("Attributes")).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                VStack(alignment: .leading) {
                    Toggle(L("Locked (read-only)"), isOn: $locked).onChange(of: locked) { _, on in setLocked(on) }
                    Toggle(L("Hidden"), isOn: $hidden).onChange(of: hidden) { _, on in setHidden(on) }
                }
                .disabled(!loadedFlags)
            }
        }
    }

    @ViewBuilder private var multiple: some View {
        let parents = Set(urls.map { $0.deletingLastPathComponent().path })
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
            row(L("Location"), parents.count == 1 ? (parents.first! as NSString).abbreviatingWithTildeInPath : L("Various folders"))
            row(L("Size"), sizeText)
            row(L("Size on disk"), Format.size(totals.allocated) + (totals.done ? "" : "…"))
            row(L("Contains"), L("%@, %@", Lp("%@ file", "%@ files", totals.files, Format.count(totals.files)),
                                      Lp("%@ folder", "%@ folders", totals.folders, Format.count(totals.folders))) + (totals.done ? "" : "…"))
        }
    }

    private var sizeText: String {
        (totals.cloudOnlyFolders > 0 ? "≥ " : "")
            + (totals.bytes < 1024 ? Format.size(totals.bytes) : L("%@ (%@ bytes)", Format.size(totals.bytes), Format.count(Int(totals.bytes))))
            + (totals.done ? "" : "…")
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func kind(_ url: URL) -> String {
        (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription) ?? ""
    }

    private func permissions(_ attrs: [FileAttributeKey: Any]) -> String {
        guard let p = (attrs[.posixPermissions] as? NSNumber)?.intValue else { return "" }
        let chars = Array("rwxrwxrwx")
        var s = ""
        for i in 0..<9 { s.append((p & (1 << (8 - i))) != 0 ? chars[i] : "-") }
        func who(_ shift: Int) -> String {
            let r = (p >> shift) & 4 != 0, w = (p >> shift) & 2 != 0
            return w ? L("Read & Write") : (r ? L("Read only") : L("No access"))
        }
        return L("%@   You (owner): %@ · Group: %@ · Everyone: %@", s, who(6), who(3), who(0))
    }

    // MARK: - Attributes

    private func loadFlags() {
        guard urls.count == 1 else { return }
        let v = try? urls[0].resourceValues(forKeys: [.isHiddenKey, .isUserImmutableKey])
        hidden = v?.isHidden ?? false
        locked = v?.isUserImmutable ?? false
        DispatchQueue.main.async { loadedFlags = true }
    }

    private func setHidden(_ on: Bool) {
        guard loadedFlags, urls.count == 1 else { return }
        var url = urls[0]
        var v = URLResourceValues()
        v.isHidden = on
        do { try url.setResourceValues(v) } catch {
            FileActions.alert(L("The Hidden attribute couldn't be changed."), info: FileActions.explain(error))
        }
    }

    private func setLocked(_ on: Bool) {
        guard loadedFlags, urls.count == 1 else { return }
        var url = urls[0]
        var v = URLResourceValues()
        v.isUserImmutable = on
        do { try url.setResourceValues(v) } catch {
            FileActions.alert(L("The Locked attribute couldn't be changed."), info: FileActions.explain(error))
        }
    }

    // MARK: - Totals

    private func computeTotals() async {
        let roots = urls
        let stream = AsyncStream<FolderTotals> { cont in
            let task = Task.detached(priority: .userInitiated) {
                var t = FolderTotals()
                var lastReport = Date()
                let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileAllocatedSizeKey,
                                              .isVolumeKey]
                for root in roots {
                    let rv = try? root.resourceValues(forKeys: Set(keys))
                    if rv?.isDirectory == true && rv?.isSymbolicLink != true {
                        if roots.count > 1 { t.folders += 1 }
                        var top = stat()
                        if lstat(root.path, &top) == 0, Dataless.check(top) {
                            t.cloudOnlyFolders += 1
                            continue
                        }
                        // Folders that are only in the cloud are counted, not
                        // opened: opening one would fetch its listing.
                        let stopped = Dataless.withoutDownloading { () -> Bool in
                            let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                                                   errorHandler: { _, _ in true })
                            while let u = e?.nextObject() as? URL {
                                if Task.isCancelled { return true }
                                let v = try? u.resourceValues(forKeys: Set(keys))
                                // Another drive mounted inside this folder isn't part of it.
                                if v?.isVolume == true {
                                    e?.skipDescendants()
                                    continue
                                }
                                if v?.isDirectory == true && v?.isSymbolicLink != true {
                                    t.folders += 1
                                    var st = stat()
                                    if lstat(u.path, &st) == 0, Dataless.check(st) {
                                        t.cloudOnlyFolders += 1
                                        e?.skipDescendants()
                                    }
                                } else {
                                    t.files += 1
                                    t.bytes += Int64(v?.fileSize ?? 0)
                                }
                                t.allocated += Int64(v?.totalFileAllocatedSize ?? 0)
                                if Date().timeIntervalSince(lastReport) > 0.2 {
                                    lastReport = Date()
                                    cont.yield(t)
                                }
                            }
                            return false
                        }
                        if stopped { cont.finish(); return }
                    } else {
                        t.files += 1
                        t.bytes += Int64(rv?.fileSize ?? 0)
                        t.allocated += Int64(rv?.totalFileAllocatedSize ?? 0)
                    }
                }
                t.done = true
                cont.yield(t)
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
        for await t in stream { totals = t }
    }
}

struct FolderTotals: Sendable {
    /// Folders inside that are only in the cloud, so their contents aren't
    /// counted: the totals are at least this much.
    var cloudOnlyFolders = 0
    var bytes: Int64 = 0
    var allocated: Int64 = 0
    var files = 0
    var folders = 0
    var done = false
}
