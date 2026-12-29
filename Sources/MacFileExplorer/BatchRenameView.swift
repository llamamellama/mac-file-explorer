import AppKit
import ExplorerCore
import SwiftUI

/// What the batch rename window works on.
struct BatchRenameTarget: Identifiable {
    let id = UUID()
    let items: [FileItem]
}

// MARK: - Renaming

/// Renames many items so that either all of them get their new names or none
/// do (BatchRename.perform), reports what went wrong, and makes it one step
/// to undo.
@MainActor
enum BatchRenamer {
    /// Renames off the main thread, then calls `done` with each URL's new
    /// location, or nil if nothing changed because something failed.
    static func rename(_ urls: [URL], to names: [String], undo: UndoManager?, done: @escaping ([URL]?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try BatchRename.perform(urls, to: names, journal: BatchRename.newJournal(key: AppModel.savedKey)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case let .failure(error):
                        report(error)
                        done(nil)
                    case let .success(changed):
                        if !changed.isEmpty { registerUndo(changed, undo: undo) }
                        done(newLocations(of: urls, after: changed))
                    }
                }
            }
        }
    }

    /// Each URL where it is now: renamed, or inside a renamed folder.
    static func newLocations(of urls: [URL], after changed: [(from: URL, to: URL)]) -> [URL] {
        var moved: [String: URL] = [:]
        for c in changed { moved[c.from.path] = c.to }
        return urls.map { moved[$0.path] ?? BatchRename.relocated($0, by: changed) }
    }

    /// Undo (and then Redo) puts the names back in one step, on the main
    /// thread so the step that reverses it is recorded in the right place.
    /// An item that was moved, renamed or deleted since keeps what it has
    /// now; the rest go back, and a message lists the ones left alone.
    private static func registerUndo(_ changed: [(from: URL, to: URL)], undo: UndoManager?) {
        guard let undo else { return }
        let ids = changed.map { FileIdentity.id($0.to) }
        undo.registerUndo(withTarget: AppModel.shared) { _ in
            MainActor.assumeIsolated {
                var intact: [(from: URL, to: URL)] = []
                var gone: [URL] = []
                for (pair, id) in zip(changed, ids) {
                    if let id, let now = FileIdentity.id(pair.to), now.isEqual(id) { intact.append(pair) } else { gone.append(pair.to) }
                }
                // An old name something else has now stays taken; the rest
                // still go back.
                // (Leaving one out can leave another's old name taken.)
                var before = 0
                repeat {
                before = intact.count
                let batch = intact.compactMap { SafeFile.identity($0.to.path) }
                intact.removeAll { pair in
                    guard let holder = SafeFile.identity(pair.from.path), !batch.contains(holder) else { return false }
                    gone.append(pair.to)
                    return true
                }
                } while intact.count != before
                if !intact.isEmpty {
                    do {
                        let back = try BatchRename.perform(intact.map(\.to), to: intact.map { $0.from.lastPathComponent },
                                                           journal: BatchRename.newJournal(key: AppModel.savedKey))
                        if !back.isEmpty { registerUndo(back, undo: undo) }
                    } catch {
                        report(error)
                        return
                    }
                }
                if !gone.isEmpty {
                    let names = gone.prefix(10).map { FileItem.visible($0.lastPathComponent) }
                    FileActions.alert(L("Some items were moved, renamed or deleted since, or their old names are taken, so they keep the names they have now."),
                                      info: names.joined(separator: "\n"))
                }
            }
        }
        undo.setActionName(L("Rename|undo"))
    }

    static func report(_ error: Error) {
        if let r = error as? BatchRename.RestoreError {
            let places = r.stranded.prefix(10).map { FileItem.visible(($0 as NSString).abbreviatingWithTildeInPath) }
            FileActions.alert(L("The items couldn't be renamed, and some couldn't be given their old names back."),
                              info: L("These are where they are now:") + "\n" + places.joined(separator: "\n")
                                + "\n\n" + FileActions.explain(r.underlying))
        } else {
            FileActions.alert(L("The items couldn't be renamed, so their names were left as they were."),
                              info: FileActions.explain(error))
        }
    }
}

// MARK: - Rules as edited

/// One rule in the window, with fields for every kind so switching kinds
/// keeps what was typed.
struct RuleDraft: Identifiable, Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case replace, changeCase, addText, number, format, addDate, remove
        var id: String { rawValue }
        var title: String {
            switch self {
            case .replace: return L("Replace Text")
            case .changeCase: return L("Change Case")
            case .addText: return L("Add Text")
            case .number: return L("Add Number")
            case .format: return L("New Name and Number")
            case .addDate: return L("Add Date")
            case .remove: return L("Remove Characters")
            }
        }
    }

    let id = UUID()
    var kind: Kind
    var find = ""
    var replaceWith = ""
    var matchCase = false
    var pattern = false
    var letterCase = BatchRename.LetterCase.title
    var text = ""
    var position = BatchRename.Position.after
    var start = 1
    var step = 1
    var digits = 2
    var separator = " "
    var dateKind = BatchRename.DateKind.created
    var dateFormat = "yyyy-MM-dd"
    var removeFirst = 0
    var removeLast = 0

    var rule: BatchRename.Rule {
        switch kind {
        case .replace: return .replace(find: find, with: replaceWith, matchCase: matchCase, pattern: pattern)
        case .changeCase: return .changeCase(letterCase)
        case .addText: return .addText(text, position)
        case .number: return .number(start: start, step: max(step, 1), digits: digits, position, separator: separator)
        case .format: return .format(text: text, start: start, digits: digits, separator: separator)
        case .addDate: return .addDate(dateKind, format: dateFormat, position, separator: separator)
        case .remove: return .remove(first: removeFirst, last: removeLast)
        }
    }

    static let dateFormats = ["yyyy-MM-dd", "yyyyMMdd", "yyyy-MM-dd HH.mm", "dd-MM-yyyy", "MM-dd-yyyy"]
}

// MARK: - The window

struct BatchRenameView: View {
    let target: BatchRenameTarget
    let model: ExplorerModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var rules: [RuleDraft] = [RuleDraft(kind: .replace)]
    @ViewState private var includeExtension = false

    private struct Row: Identifiable, Sendable {
        let id: Int
        let old: String
        let new: String
        let problem: BatchRename.Problem?
    }

    /// The rules the preview was worked out for.
    private struct Key: Equatable {
        var rules: [BatchRename.Rule]
        var includeExtension: Bool
    }

    private struct Preview {
        var key: Key?
        var rows: [Row] = []
        var error: String?
    }

    @ViewState private var preview = Preview()
    @ViewState private var renaming = false

    private var key: Key { Key(rules: rules.map(\.rule), includeExtension: includeExtension) }

    /// The new names and what's wrong with any of them. Runs off the main
    /// thread: patterns and the checks on disk take a while for many items.
    nonisolated private static func compute(_ key: Key, items: [FileItem]) -> Preview {
        // Packages (an .app, a .key) are files here, so they keep their
        // extension.
        let named = items.map { BatchRename.Item(name: $0.name, isFolder: $0.isFolder, created: $0.created, modified: $0.modified) }
        let batch = BatchRename(rules: key.rules, includeExtension: key.includeExtension)
        let newNames: [String]
        do {
            newNames = try batch.newNames(for: named)
        } catch BatchRename.RuleError.badPattern(let p) {
            return Preview(key: key, rows: [], error: L("Can't read the pattern “%@”.", p))
        } catch {
            return Preview(key: key, rows: [], error: error.localizedDescription)
        }
        let folders = items.map { $0.url.deletingLastPathComponent().standardizedFileURL.path }
        let own = Set(items.compactMap { FileIdentity.id($0.url) })
        let problems = BatchRename.problems(newNames: newNames, oldNames: items.map(\.name), folders: folders) { i, name in
            let url = items[i].url.deletingLastPathComponent().appendingPathComponent(name)
            guard FileIdentity.exists(url) else { return false }
            // One of the items being renamed holds the name now; that's fine.
            if let id = FileIdentity.id(url), own.contains(id) { return false }
            return true
        }
        let rows = items.indices.map { Row(id: $0, old: items[$0].name, new: newNames[$0], problem: problems[$0]) }
        return Preview(key: key, rows: rows, error: nil)
    }

    var body: some View {
        let p = preview
        let current = p.key == key
        let changed = p.rows.filter { $0.new != $0.old }.count
        let problems = p.rows.filter { $0.problem != nil }.count
        VStack(alignment: .leading, spacing: 14) {
            Text(Lp("Rename %@ item", "Rename %@ items", target.items.count, Format.count(target.items.count)))
                .font(.title3.bold())

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach($rules) { $rule in
                        RuleEditor(rule: $rule, canRemove: rules.count > 1) { rules.removeAll { $0.id == rule.id } }
                    }
                }
            }
            .frame(maxHeight: 220)

            HStack {
                Menu(L("Add Rule")) {
                    ForEach(RuleDraft.Kind.allCases) { kind in
                        Button(kind.title) { rules.append(RuleDraft(kind: kind)) }
                    }
                }
                .fixedSize()
                Toggle(L("Change extensions too"), isOn: $includeExtension)
                Spacer()
            }

            Divider()
            if let error = p.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            List(p.rows) { row in
                HStack(spacing: 8) {
                    Text(FileItem.visible(row.old)).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(FileItem.visible(row.new)).lineLimit(1).truncationMode(.middle)
                        .fontWeight(row.new != row.old ? .semibold : .regular)
                        .foregroundStyle(row.problem != nil ? Color.red : (row.new != row.old ? Color.primary : Color.secondary))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let problem = row.problem {
                        Text(Self.describe(problem)).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .frame(minHeight: 180)

            HStack {
                if renaming {
                    ProgressView().controlSize(.small)
                    Text(L("Renaming…")).foregroundStyle(.secondary)
                } else {
                    Text(problems > 0
                         ? Lp("%@ name can't be used", "%@ names can't be used", problems, Format.count(problems))
                         : Lp("%@ name changes", "%@ names change", changed, Format.count(changed)))
                        .foregroundStyle(problems > 0 ? Color.red : Color.secondary)
                }
                Spacer()
                Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    .disabled(renaming)
                Button(L("Rename")) { apply(p.rows) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!current || renaming || p.error != nil || problems > 0 || changed == 0)
            }
        }
        .padding(20)
        .frame(width: 720, height: 600)
        .disabled(renaming)
        .task(id: key) {
            // A short pause while typing, then the new preview.
            if preview.key != nil { try? await Task.sleep(for: .milliseconds(60)) }
            guard !Task.isCancelled else { return }
            let k = key, items = target.items
            let result = await Task.detached(priority: .userInitiated) { BatchRenameView.compute(k, items: items) }.value
            guard !Task.isCancelled else { return }
            preview = result
        }
    }

    static func describe(_ p: BatchRename.Problem) -> String {
        switch p {
        case .empty: return L("No name")
        case .badCharacter: return L("Can't contain / or :")
        case .tooLong: return L("Too long")
        case .duplicate: return L("Same as another")
        case .taken: return L("Already in the folder")
        case .hidden: return L("Starts with a dot, which hides it")
        }
    }

    private func apply(_ rows: [Row]) {
        let urls = target.items.map(\.url)
        renaming = true
        BatchRenamer.rename(urls, to: rows.map(\.new), undo: model.undoManager) { renamed in
            renaming = false
            guard let renamed else { return }
            dismiss()
            if model.isSearching { model.refresh() } else { model.reload(select: renamed) }
        }
    }
}

/// The fields for one rule.
private struct RuleEditor: View {
    @Binding var rule: RuleDraft
    let canRemove: Bool
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Picker("", selection: $rule.kind) {
                ForEach(RuleDraft.Kind.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 190)
            // The fields wrap onto another line rather than squeezing their
            // labels, since some languages need more room.
            WrappingRow(spacing: 8, lineSpacing: 6) { fields }
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { remove() } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .disabled(!canRemove)
                .help(L("Remove this rule"))
        }
    }

    @ViewBuilder private var fields: some View {
        switch rule.kind {
        case .replace:
            TextField(L("Find"), text: $rule.find).frame(width: 130)
            TextField(L("Replace with"), text: $rule.replaceWith).frame(width: 130)
            Toggle(L("Match Case"), isOn: $rule.matchCase)
            Toggle(L("Pattern"), isOn: $rule.pattern)
                .help(L("Find is a regular expression; Replace with can use $1, $2 for its groups."))
        case .changeCase:
            Picker("", selection: $rule.letterCase) {
                Text(L("lowercase")).tag(BatchRename.LetterCase.lower)
                Text(L("UPPERCASE")).tag(BatchRename.LetterCase.upper)
                Text(L("Title Case")).tag(BatchRename.LetterCase.title)
                Text(L("Sentence case")).tag(BatchRename.LetterCase.sentence)
            }
            .labelsHidden().frame(width: 160)
        case .addText:
            TextField(L("Text"), text: $rule.text).frame(width: 160)
            positionPicker
        case .number:
            numberFields(step: true)
            positionPicker
            separatorField
        case .format:
            TextField(L("New name"), text: $rule.text).frame(width: 130)
            separatorField
            numberFields(step: false)
        case .addDate:
            Picker("", selection: $rule.dateKind) {
                Text(L("Date Created")).tag(BatchRename.DateKind.created)
                Text(L("Date Modified")).tag(BatchRename.DateKind.modified)
            }
            .labelsHidden().frame(width: 130)
            Picker("", selection: $rule.dateFormat) {
                ForEach(RuleDraft.dateFormats, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().frame(width: 150)
            positionPicker
            separatorField
        case .remove:
            Stepper(Lp("First %@ character", "First %@ characters", rule.removeFirst, String(rule.removeFirst)),
                    value: $rule.removeFirst, in: 0...255)
            Stepper(Lp("Last %@ character", "Last %@ characters", rule.removeLast, String(rule.removeLast)),
                    value: $rule.removeLast, in: 0...255)
        }
    }

    private var positionPicker: some View {
        Picker("", selection: $rule.position) {
            Text(L("Before name")).tag(BatchRename.Position.before)
            Text(L("After name")).tag(BatchRename.Position.after)
        }
        .labelsHidden().frame(width: 120)
    }

    private var separatorField: some View {
        TextField(L("Separator"), text: $rule.separator).frame(width: 60)
            .help(L("Goes between the name and what's added"))
    }

    @ViewBuilder private func numberFields(step: Bool) -> some View {
        Stepper(L("Start at %@", String(rule.start)), value: $rule.start, in: 0...999_999)
        if step { Stepper(L("Count by %@", String(rule.step)), value: $rule.step, in: 1...1000) }
        Stepper(Lp("%@ digit", "%@ digits", rule.digits, String(rule.digits)), value: $rule.digits, in: 1...8)
    }
}

/// Lays its views out left to right at their natural size, starting a new
/// line when the next one doesn't fit.
struct WrappingRow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for (i, size) in zip(row.indices, row.sizes) {
                // Each view sits on the line's text baseline area: centered in its line.
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), anchor: .topLeading,
                                  proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var sizes: [CGSize] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (i, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width && !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
            row.sizes.append(size)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
