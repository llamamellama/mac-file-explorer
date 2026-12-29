import AppKit
import ExplorerCore
import SwiftUI

extension Notification.Name {
    /// Posted when a setting that changes how folders are listed changes.
    static let explorerListPrefsChanged = Notification.Name("MacFileExplorer.listPrefsChanged")
}

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label(L("General"), systemImage: "gearshape") }
            IndexSettings().tabItem { Label(L("Search & Index"), systemImage: "magnifyingglass") }
            ShortcutsList().tabItem { Label(L("Shortcuts"), systemImage: "keyboard") }
        }
        .frame(width: 560, height: 520)
    }
}

struct GeneralSettings: View {
    @AppStorage(Pref.startLocation) private var start = "thisMac"
    @AppStorage(Pref.defaultView) private var defaultView = ViewMode.details.rawValue
    @AppStorage(Pref.showExtensions) private var showExtensions = true
    @AppStorage(Pref.showHidden) private var showHidden = false
    @AppStorage(Pref.foldersFirst) private var foldersFirst = true
    @AppStorage(Pref.globalShortcut) private var shortcut = GlobalShortcut.Choice.controlOptionSpace.rawValue

    var body: some View {
        Form {
            LanguagePicker()
            Text(L("Changing the language restarts the app."))
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker(L("Open new windows to"), selection: $start) {
                Text(L("This Mac")).tag("thisMac")
                Text(L("Home")).tag("home")
                Text(L("Desktop")).tag("desktop")
                Text(L("Documents")).tag("documents")
                Text(L("Downloads")).tag("downloads")
            }
            Picker(L("Default view"), selection: $defaultView) {
                ForEach(ViewMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle(L("Show file name extensions"), isOn: $showExtensions)
            Toggle(L("Show hidden items"), isOn: $showHidden)
            Toggle(L("Keep folders on top when sorting by name"), isOn: $foldersFirst)
                .onChange(of: foldersFirst) { NotificationCenter.default.post(name: .explorerListPrefsChanged, object: nil) }
            Picker(L("Search from any app"), selection: $shortcut) {
                ForEach(GlobalShortcut.Choice.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .onChange(of: shortcut) { GlobalShortcut.apply() }
            if shortcut != GlobalShortcut.Choice.off.rawValue && !GlobalShortcut.isRegistered {
                Text(L("Another app already uses this shortcut. Choose a different one."))
                    .font(.callout).foregroundStyle(.orange)
            }
            Text(L("Extensions and hidden items apply to new windows. Use the View menu to change them in an open window."))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

struct IndexSettings: View {
    private var app: AppModel { AppModel.shared }
    @AppStorage(Pref.includeExternal) private var includeExternal = false
    @AppStorage(Pref.searchIncludeHidden) private var includeHidden = true
    @AppStorage(Pref.searchIncludeSystem) private var includeSystem = true
    @AppStorage(Pref.searchInsideWords) private var insideWords = false
    @ViewState private var excluded: [String] = UserDefaults.standard.stringArray(forKey: Pref.excludedPaths) ?? []
    @ViewState private var selectedExclusion: String?

    var body: some View {
        Form {
            Section(L("Index")) {
                LabeledContent(L("Status")) { Text(statusText).multilineTextAlignment(.trailing) }
                LabeledContent(L("Full Disk Access")) {
                    if app.hasFullDiskAccess {
                        Label(L("Allowed"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        HStack {
                            Label(L("Not allowed"), systemImage: "lock.fill").foregroundStyle(.orange)
                            Button(L("Open Privacy Settings…")) { AppModel.openFullDiskAccessSettings() }
                        }
                    }
                }
                if !app.hasFullDiskAccess {
                    Text(L("Without Full Disk Access, macOS keeps some folders private, such as app data in ~/Library/Containers, Mail and Messages. Turn on Mac File Explorer under Privacy & Security › Full Disk Access, then come back to the app. If it still shows Not allowed, quit and reopen the app."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle(L("Include external drives"), isOn: $includeExternal)
                    .onChange(of: includeExternal) { app.indexSettingsChanged() }
                HStack {
                    Spacer()
                    Button(L("Rebuild Index")) { app.rebuildIndex() }
                        .disabled(isBusy)
                }
            }
            Section(L("Search|heading")) {
                Toggle(L("Include hidden files in results"), isOn: $includeHidden)
                Toggle(L("Include system and Library files in results"), isOn: $includeSystem)
                Toggle(L("Match text inside words (“plan” also finds “explanation”)"), isOn: $insideWords)
                Text(L("These are the defaults for new windows. Change them for one search from the filter menu in the search box."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section(L("Folders not to index")) {
                List(selection: $selectedExclusion) {
                    ForEach(excluded, id: \.self) { Text(($0 as NSString).abbreviatingWithTildeInPath).tag($0) }
                }
                .frame(minHeight: 70)
                HStack {
                    Button { addExclusion() } label: { Image(systemName: "plus") }
                    Button { removeExclusion() } label: { Image(systemName: "minus") }
                        .disabled(selectedExclusion == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
            }
            Section(L("Privacy")) {
                Text(L("The index of file names stays on this Mac. It's saved encrypted (AES-256) with a key kept in your login Keychain, and only your user account can open its folder. Mac File Explorer makes no network connections."))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    private var isBusy: Bool {
        switch app.indexStatus.phase {
        case .scanning, .loading, .starting: return true
        default: return app.indexStatus.isRebuildingInBackground
        }
    }

    private var statusText: String {
        let s = app.indexStatus
        switch s.phase {
        case .starting, .loading: return L("Loading…")
        case let .scanning(n): return Lp("Building… %@ item so far", "Building… %@ items so far", n, Format.count(n))
        case let .failed(message): return L("Error: %@", message)
        case .ready:
            var parts = [Format.items(s.fileCount)]
            if s.isAddingProtectedFolders { parts.append(L("adding protected folders")) }
            if let b = s.builtAt { parts.append(L("built %@", Format.date(b))) }
            var t = parts.joined(separator: L(", "))
            if s.isRebuildingInBackground { t += L(" (rebuilding)") }
            return t
        }
    }

    private func addExclusion() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("Don't Index")
        panel.message = L("Choose folders to leave out of the search index")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !excluded.contains(url.path) { excluded.append(url.path) }
        saveExclusions()
    }

    private func removeExclusion() {
        guard let s = selectedExclusion else { return }
        excluded.removeAll { $0 == s }
        selectedExclusion = nil
        saveExclusions()
    }

    private func saveExclusions() {
        UserDefaults.standard.set(excluded, forKey: Pref.excludedPaths)
        app.indexSettingsChanged()
    }
}

struct ShortcutsList: View {
    static let groups: [(String, [(String, String)])] = [
        (L("Windows and tabs"), [
            ("⌘N", L("New window")), ("⌘T", L("New tab")), ("⌘W", L("Close tab")), (L("⌃Tab"), L("Next tab")),
        ]),
        (L("Go"), [
            (L("⌘[  or  mouse back button"), L("Back")), (L("⌘]  or  mouse forward button"), L("Forward")), ("⌘↑", L("Up to parent folder")),
            ("⌘L", L("Type in the address bar")), ("⇧⌘G", L("Go to folder")), ("⇧⌘C", L("This Mac")), ("⇧⌘H", L("Home")),
            ("⇧⌘P", L("Jump to a folder or command")),
        ]),
        (L("Search|heading"), [
            (L("⌘F  or  ⌘E"), L("Search")), (L("⌃⌥Space"), L("Search from any app (Settings › General)")), (L("Esc"), L("Clear the search")),
            ("⌥⌘R", L("Open file location")),
        ]),
        (L("Files"), [
            (L("Return"), L("Open")), (L("Space"), L("Quick Look")), (L("F2  or  ⇧⌘Return"), L("Rename")),
            (L("Tab  /  ⇧Tab"), L("While renaming: save and rename the next or previous item")), ("⌘D", L("Duplicate")),
            ("⇧⌘N", L("New folder")),
            ("⌘C / ⌘X / ⌘V", L("Copy / cut / paste")), (L("Delete  or  ⌘⌫"), L("Move to Trash")),
            (L("⇧Delete  or  ⇧⌘⌫"), L("Delete permanently")), ("⌘I", L("Properties")), ("⌥⌘C", L("Copy as path")), ("⌘Z", L("Undo")),
            ("⌘A", L("Select all")),
        ]),
        (L("View"), [
            ("⌘1 … ⌘8", L("Extra large icons … Content")), ("⌘=  /  ⌘-", L("Bigger / smaller icons")),
            ("⌘9", L("Columns")), ("←  /  →", L("In Columns: back a column, or into the selected folder")),
            ("⌥P", L("Preview pane")), ("⌥⇧P", L("Details pane")), ("⇧⌘.", L("Show hidden items")), (L("⌘R  or  F5"), L("Refresh")),
        ]),
    ]

    var body: some View {
        Form {
            ForEach(Self.groups, id: \.0) { title, rows in
                Section(title) {
                    ForEach(rows, id: \.0) { key, action in
                        LabeledContent(action) { Text(key).font(.body.monospaced()).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Search tips

struct SearchTipsView: View {
    @Environment(\.dismiss) private var dismiss

    static let tips: [(String, String)] = [
        ("report", L("Names with a word that starts with “report”, anywhere on this Mac")),
        ("tax 2024", L("Both words, in any order")),
        ("\"annual report\"", L("The exact phrase")),
        ("invoice | receipt", L("Either word (OR also works)")),
        ("(invoice OR receipt) 2024", L("Parentheses group words")),
        ("photo -thumb", L("Leave out names with “thumb” (or NOT, !)")),
        ("*.psd  or  IMG_????.jpg", L("Wildcards: * is any text, ? is one character")),
        ("ext:pdf  or  ext:jpg;png", L("By extension")),
        ("kind:image  kind:video  kind:folder", L("By kind: folder, file, image, video, audio, document, archive, app, code, pdf, text")),
        ("size:>100mb  size:large  size:1mb..10mb", L("By size: empty, tiny, small, medium, large, huge, gigantic")),
        ("dm:today  dm:lastweek  dm:7d  dm:2024-03", L("By date modified, also dm:>2024-01-01 or ranges with ..")),
        ("dc:thismonth  dc:2023  dc:2024-01..2024-06", L("By date created, with the same date words")),
        ("in:~/Documents budget", L("Only inside a folder")),
        ("projects/notes", L("A / matches the folder path, too")),
        ("folder:src  file:readme", L("Only folders, or only files")),
        ("regex:^IMG_\\d{4}", L("A pattern (regular expression) for the name")),
        ("tag:red  tag:\"Project X\"  -tag:done", L("By Finder tag, from Spotlight")),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Search tips")).font(.title2.bold())
            Text(L("Search looks at the names of every file and folder on this Mac. Combine words and filters as you like."))
                .foregroundStyle(.secondary)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(Self.tips, id: \.0) { example, meaning in
                    GridRow {
                        Text(example).font(.body.monospaced()).textSelection(.enabled)
                        Text(meaning).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text(L("A word matches where a word in the name starts: “plan” finds “Site Plan.pdf” and “floorPlan”, not “explanation”. Capital letters and accents don't matter: “deja” finds “Déjà vu”. Turn on Match Inside Words in the filter menu to match anywhere. To search inside files instead, choose “File contents (Spotlight)”."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 640)
    }
}

// MARK: - First run

/// The two ways to let search see protected folders, shown in a tinted box
/// so it's the first thing people notice.
struct AccessSteps: View {
    let allowed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "hand.raised.fill").foregroundStyle(Color.accentColor)
                Text(L("Give search access to your files")).font(.title3.bold())
            }
            step(1, L("Allow Full Disk Access"), badge: L("Recommended"),
                 L("So search can see every file, and macOS stops asking about each folder.")) {
                HStack(spacing: 10) {
                    if allowed {
                        Label(L("Allowed"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green).font(.headline)
                    } else {
                        Button(L("Open Full Disk Access Settings")) { AppModel.openFullDiskAccessSettings() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                        Label(L("Not allowed yet"), systemImage: "lock.fill").foregroundStyle(.orange)
                    }
                }
                if !allowed {
                    Text(L("In the list, turn on Mac File Explorer. If it isn't there, click +, then choose it in Applications. Then come back to this window. If it still says “Not allowed yet”, quit and reopen Mac File Explorer."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            step(2, L("Or answer the folder questions"), badge: nil,
                 allowed ? L("Not needed: Full Disk Access covers every folder.")
                         : L("Without Full Disk Access, macOS asks about Desktop, Documents, Downloads and cloud folders such as iCloud Drive after you continue. Click Allow for each, or those folders can't be searched.")) {
                EmptyView()
            }
            .opacity(allowed ? 0.6 : 1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.35)))
    }

    private func step<Extra: View>(_ n: Int, _ title: String, badge: String?, _ text: String,
                                   @ViewBuilder extra: () -> Extra) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.headline).foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(title).font(.headline)
                    if let badge {
                        Text(badge).font(.caption.bold()).foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                    }
                }
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                extra()
            }
        }
    }
}


struct OnboardingView: View {
    let onDone: () -> Void
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let allowed = app.hasFullDiskAccess
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Spacer()
                LanguagePicker()
                    .fixedSize()
                    .help(L("Optional. The app restarts in the language you pick."))
            }
            .padding(.bottom, -8)
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading) {
                    Text(L("Welcome to Mac File Explorer")).font(.title.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("Find any file on this Mac as you type, and see the folder it's in.")).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            AccessSteps(allowed: allowed)

            point("lock.shield", L("Your data stays here"),
                  L("The list of file names is saved encrypted on this Mac, with the key in your Keychain. The app makes no network connections."))

            HStack {
                Spacer()
                if allowed {
                    Button(L("Get Started")) { onDone() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                } else {
                    Button(L("Continue Without Full Disk Access")) { onDone() }
                        .controlSize(.large)
                }
            }
        }
        .padding(26)
        .frame(width: 560)
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Color.accentColor).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
