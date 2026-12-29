import AppKit
import ExplorerCore
import SwiftUI

/// Finder tags in the app: their colors, the dots after a name, and the
/// Tags menu that adds and removes them.
@MainActor
enum TagUI {
    /// Finder's color for a tag's color number; nil for no color.
    static func color(_ c: Int) -> NSColor? {
        switch c {
        case 1: return .systemGray
        case 2: return .systemGreen
        case 3: return .systemPurple
        case 4: return .systemBlue
        case 5: return .systemYellow
        case 6: return .systemRed
        case 7: return .systemOrange
        default: return nil
        }
    }

    /// The seven color tags, in Finder's order, with the names macOS gives
    /// them in the system's language ("Red", "赤" …).
    static var colorTags: [FinderTag] {
        let names = NSWorkspace.shared.fileLabels
        return [6, 7, 5, 2, 4, 3, 1].compactMap { c in
            names.indices.contains(c) ? FinderTag(name: names[c], color: c) : nil
        }
    }

    /// Up to three overlapping dots, as Finder draws them after a name. A
    /// tag with no color is an empty circle. Drawn when shown, so the colors
    /// follow light and dark mode.
    static func dots(_ tags: [FinderTag], height: CGFloat) -> NSImage? {
        let shown = Array(tags.prefix(3))
        guard !shown.isEmpty else { return nil }
        let d = (height * 0.72).rounded()
        let step = (d * 0.55).rounded()
        let size = NSSize(width: d + step * CGFloat(shown.count - 1) + 2, height: d + 2)
        let image = NSImage(size: size, flipped: false) { _ in
            for (k, tag) in shown.enumerated() {
                let rect = NSRect(x: 1 + step * CGFloat(k), y: 1, width: d, height: d)
                let circle = NSBezierPath(ovalIn: rect)
                if let c = color(tag.color) {
                    c.setFill()
                    circle.fill()
                    // A thin ring in the background color keeps overlapping
                    // dots apart.
                    NSColor.textBackgroundColor.setStroke()
                    circle.lineWidth = 1
                    circle.stroke()
                } else {
                    NSColor.textBackgroundColor.setFill()
                    circle.fill()
                    let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
                    NSColor.secondaryLabelColor.setStroke()
                    ring.lineWidth = 1.2
                    ring.stroke()
                }
            }
            return true
        }
        image.accessibilityDescription = tagList(tags)
        return image
    }

    /// One dot, for menus and the sidebar.
    static func swatch(_ tag: FinderTag, size: CGFloat = 12) -> NSImage {
        dots([tag], height: size / 0.72) ?? NSImage()
    }

    /// "Tags: Red, Work", for tooltips and VoiceOver.
    static func tagList(_ tags: [FinderTag]) -> String {
        L("Tags: %@", tags.map { FileItem.visible($0.name) }.joined(separator: ", "))
    }

    /// The name and dots, with the name shortened in the middle if the row is
    /// too narrow, so the dots stay in view.
    static func appendDots(_ tags: [FinderTag], to s: NSMutableAttributedString, fontSize: CGFloat) {
        guard let image = dots(tags, height: fontSize + 1) else { return }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: -1, width: image.size.width, height: image.size.height)
        s.append(NSAttributedString(string: " "))
        s.append(NSAttributedString(attachment: attachment))
    }

    // MARK: - Editing

    /// Tags to offer in the menu: the seven colors, then every other tag in
    /// use on this Mac or on the selection.
    static func choices(for items: [FileItem]) -> [FinderTag] {
        var out = colorTags
        var seen = Set(out.map { FinderTags.fold($0.name) })
        for t in AppModel.shared.tagsInUse + items.flatMap(\.tags) where seen.insert(FinderTags.fold(t.name)).inserted {
            out.append(t)
        }
        return out
    }

    /// The color a tag gets when it's added: the color it has where it's
    /// used already, a color tag's own color, or none.
    static func color(forNewTag name: String) -> Int {
        let key = FinderTags.fold(name)
        if let t = AppModel.shared.tagsInUse.first(where: { FinderTags.fold($0.name) == key }) { return t.color }
        return colorTags.first { FinderTags.fold($0.name) == key }?.color ?? 0
    }

    /// The Tags submenu for the selection. A check means every selected item
    /// has the tag; a dash means some do. Choosing a tag adds it to all of
    /// them, or takes it off all of them if they all have it.
    static func menuItem(for items: [FileItem], model: ExplorerModel) -> NSMenuItem {
        let root = NSMenuItem(title: L("Tags"), action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)
        let menu = NSMenu()
        // Items here are enabled or not as set below, not by the menu.
        menu.autoenablesItems = false
        var counts: [String: Int] = [:]
        for item in items {
            for key in Set(item.tags.map { FinderTags.fold($0.name) }) { counts[key, default: 0] += 1 }
        }
        for tag in choices(for: items) {
            let count = counts[FinderTags.fold(tag.name)] ?? 0
            let item = ActionMenuItem(FileItem.visible(tag.name)) { toggle(tag, items: items, model: model) }
            item.image = swatch(tag)
            item.state = count == items.count ? .on : (count > 0 ? .mixed : .off)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(L("New Tag…")) { askForNewTag(items, model: model) })
        let clear = ActionMenuItem(L("Remove All Tags")) { change(items, model: model, .removeAll) }
        clear.isEnabled = !counts.isEmpty
        menu.addItem(clear)
        root.submenu = menu
        return root
    }

    /// Adds the tag to every item, or takes it off every item if they all
    /// have it.
    static func toggle(_ tag: FinderTag, items: [FileItem], model: ExplorerModel) {
        if items.allSatisfy({ $0.hasTag(tag.name) }) {
            change(items, model: model, .remove(tag.name))
        } else {
            change(items, model: model, .add(FinderTag(name: tag.name, color: color(forNewTag: tag.name))))
        }
    }

    static func askForNewTag(_ items: [FileItem], model: ExplorerModel) {
        let alert = NSAlert()
        alert.messageText = Lp("Add a tag to %@ item", "Add a tag to %@ items", items.count, Format.count(items.count))
        alert.informativeText = L("Type a name for the tag. Finder shows it too.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = L("Tag name")
        alert.accessoryView = field
        alert.addButton(withTitle: L("Add Tag"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            let name = FinderTags.clean(field.stringValue)
            guard response == .alertFirstButtonReturn, !name.isEmpty else { return }
            change(items, model: model, .add(FinderTag(name: name, color: color(forNewTag: name))))
        }
        if let w = model.window { alert.beginSheetModal(for: w, completionHandler: finish) } else { finish(alert.runModal()) }
    }

    /// A change to make to each item's tags.
    enum Edit: Sendable {
        case add(FinderTag)
        case remove(String)
        case removeAll

        func applied(to tags: [FinderTag]) -> [FinderTag] {
            switch self {
            case let .add(t):
                return tags.contains { FinderTags.fold($0.name) == FinderTags.fold(t.name) } ? tags : tags + [t]
            case let .remove(name):
                return tags.filter { FinderTags.fold($0.name) != FinderTags.fold(name) }
            case .removeAll:
                return []
            }
        }
    }

    /// Makes the change to each item's tags as they are on disk now, not as
    /// the list last read them, so tags added in Finder meanwhile stay. The
    /// other tags keep their colors. The files are written off the main
    /// thread; the change is one step to undo.
    static func change(_ items: [FileItem], model: ExplorerModel, _ edit: Edit) {
        let paths = items.map(\.url.path)
        let undo = model.undoManager
        DispatchQueue.global(qos: .userInitiated).async {
            var before: [(String, [FinderTag])] = []
            var problems: [String] = []
            for path in paths {
                do {
                    let old = try FinderTags.readToEdit(path: path)
                    let new = edit.applied(to: old)
                    guard new != old else { continue }
                    try FinderTags.write(new, path: path)
                    before.append((path, old))
                } catch {
                    problems.append("\(FileItem.visible((path as NSString).lastPathComponent)): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if !before.isEmpty {
                        registerUndo(before, model: model, undo: undo)
                        if case let .add(t) = edit { AppModel.shared.noteTagsUsed([t]) }
                    }
                    model.refreshRows()
                    if !problems.isEmpty {
                        let alert = NSAlert()
                        alert.messageText = L("Some tags couldn't be changed.")
                        alert.informativeText = problems.prefix(10).joined(separator: "\n")
                        if let w = model.window { alert.beginSheetModal(for: w) } else { alert.runModal() }
                    }
                }
            }
        }
    }

    /// Undo puts each item's tags back as they were, colors included; that
    /// in turn registers Redo. It runs on the main thread so the step that
    /// reverses it is recorded in the right place.
    private static func registerUndo(_ states: [(String, [FinderTag])], model: ExplorerModel, undo: UndoManager?) {
        guard let undo else { return }
        undo.registerUndo(withTarget: model) { m in
            MainActor.assumeIsolated {
                var now: [(String, [FinderTag])] = []
                for (path, tags) in states {
                    let current = FinderTags.read(path: path)
                    if (try? FinderTags.write(tags, path: path)) != nil { now.append((path, current)) }
                }
                registerUndo(now, model: m, undo: undo)
                m.refreshRows()
            }
        }
        undo.setActionName(L("Change Tags|undo"))
    }
}

extension FileItem {
    func hasTag(_ name: String) -> Bool {
        let n = FinderTags.fold(name)
        return tags.contains { FinderTags.fold($0.name) == n }
    }
}

/// The sidebar's Tags section: every tag in use. Clicking one searches the
/// Mac for it.
struct SidebarTags: View {
    let model: ExplorerModel
    private var app: AppModel { AppModel.shared }

    var body: some View {
        if !app.tagsInUse.isEmpty {
            Section(L("Tags")) {
                ForEach(app.tagsInUse) { tag in
                    Button {
                        // Tags are found by name search, not in file contents.
                        model.searchMode = .names
                        model.useSearch(SidebarTags.query(for: tag.name))
                    } label: {
                        Label {
                            Text(FileItem.visible(tag.name)).lineLimit(1)
                        } icon: {
                            Image(nsImage: TagUI.swatch(tag))
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L("Find everything tagged “%@”", FileItem.visible(tag.name)))
                }
            }
        }
    }

    /// The search for one tag. Quotes make it that one name exactly, even
    /// with spaces, commas or `*` in it; a quote mark in it is written \".
    static func query(for name: String) -> String {
        "tag:" + SearchQuery.quoted(name)
    }
}
