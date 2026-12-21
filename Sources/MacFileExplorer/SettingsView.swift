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
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            IndexSettings().tabItem { Label("Search & Index", systemImage: "magnifyingglass") }
            ShortcutsList().tabItem { Label("Shortcuts", systemImage: "keyboard") }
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
            Picker("Open new windows to", selection: $start) {
                Text("This Mac").tag("thisMac")
                Text("Home").tag("home")
                Text("Desktop").tag("desktop")
                Text("Documents").tag("documents")
                Text("Downloads").tag("downloads")
            }
            Picker("Default view", selection: $defaultView) {
                ForEach(ViewMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("Show file name extensions", isOn: $showExtensions)
            Toggle("Show hidden items", isOn: $showHidden)
            Toggle("Keep folders on top when sorting by name", isOn: $foldersFirst)
                .onChange(of: foldersFirst) { NotificationCenter.default.post(name: .explorerListPrefsChanged, object: nil) }
            Picker("Search from any app", selection: $shortcut) {
                ForEach(GlobalShortcut.Choice.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .onChange(of: shortcut) { GlobalShortcut.apply() }
            if shortcut != GlobalShortcut.Choice.off.rawValue && !GlobalShortcut.isRegistered {
                Text("Another app already uses this shortcut. Choose a different one.")
                    .font(.callout).foregroundStyle(.orange)
            }
            Text("Extensions and hidden items apply to new windows. Use the View menu to change them in an open window.")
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
            Section("Index") {
                LabeledContent("Status") { Text(statusText).multilineTextAlignment(.trailing) }
                LabeledContent("Full Disk Access") {
                    if app.hasFullDiskAccess {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        HStack {
                            Label("Not allowed", systemImage: "lock.fill").foregroundStyle(.orange)
                            Button("Open Privacy Settings…") { AppModel.openFullDiskAccessSettings() }
                        }
                    }
                }
                if !app.hasFullDiskAccess {
                    Text("Without Full Disk Access, macOS keeps some folders private, such as app data in ~/Library/Containers, Mail and Messages. Turn on Mac File Explorer under Privacy & Security › Full Disk Access, then come back to the app. If it still shows Not allowed, quit and reopen the app.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Include external drives", isOn: $includeExternal)
                    .onChange(of: includeExternal) { app.indexSettingsChanged() }
                HStack {
                    Spacer()
                    Button("Rebuild Index") { app.rebuildIndex() }
                        .disabled(isBusy)
                }
            }
            Section("Search") {
                Toggle("Include hidden files in results", isOn: $includeHidden)
                Toggle("Include system and Library files in results", isOn: $includeSystem)
                Toggle("Match text inside words (“plan” also finds “explanation”)", isOn: $insideWords)
                Text("These are the defaults for new windows. Change them for one search from the filter menu in the search box.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Folders not to index") {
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
            Section("Privacy") {
                Text("The index of file names stays on this Mac. It's saved encrypted (AES-256) with a key kept in your login Keychain, and only your user account can open its folder. Mac File Explorer makes no network connections.")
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
        case .starting, .loading: return "Loading…"
        case let .scanning(n): return "Building… \(Format.count(n)) items so far"
        case let .failed(message): return "Error: \(message)"
        case .ready:
            var t = "\(Format.count(s.fileCount)) items"
            if s.isAddingProtectedFolders { t += ", adding protected folders" }
            if let b = s.builtAt { t += ", built \(Format.date(b))" }
            if s.isRebuildingInBackground { t += " (rebuilding)" }
            return t
        }
    }

    private func addExclusion() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Don't Index"
        panel.message = "Choose folders to leave out of the search index"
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
        ("Windows and tabs", [
            ("⌘N", "New window"), ("⌘T", "New tab"), ("⌘W", "Close tab"), ("⌃Tab", "Next tab"),
        ]),
        ("Go", [
            ("⌘[  or  mouse back button", "Back"), ("⌘]  or  mouse forward button", "Forward"), ("⌘↑", "Up to parent folder"),
            ("⌘L", "Type in the address bar"), ("⇧⌘G", "Go to folder"), ("⇧⌘C", "This Mac"), ("⇧⌘H", "Home"),
        ]),
        ("Search", [
            ("⌘F  or  ⌘E", "Search"), ("⌃⌥Space", "Search from any app (Settings › General)"), ("Esc", "Clear the search"),
            ("⌥⌘R", "Open file location"),
        ]),
        ("Files", [
            ("Return", "Open"), ("Space", "Quick Look"), ("F2  or  ⇧⌘Return", "Rename"),
            ("Tab  /  ⇧Tab", "While renaming: save and rename the next or previous item"), ("⌘D", "Duplicate"),
            ("⇧⌘N", "New folder"),
            ("⌘C / ⌘X / ⌘V", "Copy / cut / paste"), ("Delete  or  ⌘⌫", "Move to Trash"),
            ("⇧Delete  or  ⇧⌘⌫", "Delete permanently"), ("⌘I", "Properties"), ("⌥⌘C", "Copy as path"), ("⌘Z", "Undo"),
            ("⌘A", "Select all"),
        ]),
        ("View", [
            ("⌘1 … ⌘8", "Extra large icons … Content"), ("⌘=  /  ⌘-", "Bigger / smaller icons"),
            ("⌥P", "Preview pane"), ("⌥⇧P", "Details pane"), ("⇧⌘.", "Show hidden items"), ("⌘R  or  F5", "Refresh"),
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
        ("report", "Names with a word that starts with “report”, anywhere on this Mac"),
        ("tax 2024", "Both words, in any order"),
        ("\"annual report\"", "The exact phrase"),
        ("invoice | receipt", "Either word (OR also works)"),
        ("(invoice OR receipt) 2024", "Parentheses group words"),
        ("photo -thumb", "Leave out names with “thumb” (or NOT, !)"),
        ("*.psd  or  IMG_????.jpg", "Wildcards: * is any text, ? is one character"),
        ("ext:pdf  or  ext:jpg;png", "By extension"),
        ("kind:image  kind:video  kind:folder", "By kind: folder, file, image, video, audio, document, archive, app, code, pdf, text"),
        ("size:>100mb  size:large  size:1mb..10mb", "By size: empty, tiny, small, medium, large, huge, gigantic"),
        ("dm:today  dm:lastweek  dm:7d  dm:2024-03", "By date modified, also dm:>2024-01-01 or ranges with .."),
        ("dc:thismonth  dc:2023  dc:2024-01..2024-06", "By date created, with the same date words"),
        ("in:~/Documents budget", "Only inside a folder"),
        ("projects/notes", "A / matches the folder path, too"),
        ("folder:src  file:readme", "Only folders, or only files"),
        ("regex:^IMG_\\d{4}", "A pattern (regular expression) for the name"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Search tips").font(.title2.bold())
            Text("Search looks at the names of every file and folder on this Mac. Combine words and filters as you like.")
                .foregroundStyle(.secondary)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(Self.tips, id: \.0) { example, meaning in
                    GridRow {
                        Text(example).font(.body.monospaced()).textSelection(.enabled)
                        Text(meaning).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("A word matches where a word in the name starts: “plan” finds “Site Plan.pdf” and “floorPlan”, not “explanation”. Capital letters and accents don't matter: “deja” finds “Déjà vu”. Turn on Match Inside Words in the filter menu to match anywhere. To search inside files instead, choose “File contents (Spotlight)”.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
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
                Text("Give search access to your files").font(.title3.bold())
            }
            step(1, "Allow Full Disk Access", badge: "Recommended",
                 "So search can see every file, and macOS stops asking about each folder.") {
                HStack(spacing: 10) {
                    if allowed {
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green).font(.headline)
                    } else {
                        Button("Open Full Disk Access Settings") { AppModel.openFullDiskAccessSettings() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                        Label("Not allowed yet", systemImage: "lock.fill").foregroundStyle(.orange)
                    }
                }
                if !allowed {
                    Text("In the list, turn on Mac File Explorer. If it isn't there, click +, then choose it in Applications. Then come back to this window. If it still says “Not allowed yet”, quit and reopen Mac File Explorer.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            step(2, "Or answer the folder questions", badge: nil,
                 allowed ? "Not needed: Full Disk Access covers every folder."
                         : "Without Full Disk Access, macOS asks about Desktop, Documents, Downloads and cloud folders such as iCloud Drive after you continue. Click Allow for each, or those folders can't be searched.") {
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
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading) {
                    Text("Welcome to Mac File Explorer").font(.title.bold())
                    Text("Find any file on this Mac as you type, and see the folder it's in.").foregroundStyle(.secondary)
                }
            }

            AccessSteps(allowed: allowed)

            point("lock.shield", "Your data stays here",
                  "The list of file names is saved encrypted on this Mac, with the key in your Keychain. The app makes no network connections.")

            HStack {
                Spacer()
                if allowed {
                    Button("Get Started") { onDone() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                } else {
                    Button("Continue Without Full Disk Access") { onDone() }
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
