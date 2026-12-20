# Mac File Explorer

A native Mac file browser that works like Windows File Explorer. It has
tabs, an address bar with breadcrumbs, a command bar, a navigation pane, and
Details and icon views.

Its main feature is search. Type part of a name and it finds every matching
file and folder on the Mac in milliseconds, with the folder each one is in.
Finder's Spotlight search skips system folders, hidden files and much more,
and hides where files are.

## Get it running

You need macOS 14 or later and the Xcode Command Line Tools
(`xcode-select --install`). The full Xcode app isn't needed.

```bash
cd ~/Projects/mac-file-explorer
```

```bash
scripts/build-app.sh
```

```bash
open "dist/Mac File Explorer.app"
```

To copy the app into `~/Applications` as well:

```bash
scripts/build-app.sh --install
```

### The first launch

1. A welcome screen explains search and privacy. Click **Get Started**.
2. macOS asks whether the app may see Desktop, Documents, Downloads and any
   cloud folders (iCloud Drive, OneDrive). Click **Allow** so they're
   searchable.
3. The index builds in about 20 to 60 seconds. The status bar shows the
   progress. After that the app loads its saved index at launch and keeps it
   up to date as files change.

**Full Disk Access (optional):** go to System Settings › Privacy & Security ›
Full Disk Access and turn on Mac File Explorer. Then quit and reopen the app.
Search will then also cover app data that macOS keeps private, with no
folder questions. Settings › Search & Index shows whether it's on.

Each run of `build-app.sh` gives the app a new ad hoc signature. macOS then
treats it as a new app, so you need to allow Full Disk Access and the
folders again.

## Searching

Press ⌘F (or click the search box) and type. Results appear as you type.

| Type | Finds |
|---|---|
| `report` | Names containing "report", anywhere on the Mac |
| `tax 2024` | Both words, in any order |
| `"annual report"` | The exact phrase |
| `invoice \| receipt` or `invoice OR receipt` | Either word |
| `photo -thumb` | "photo" but not "thumb" (also `NOT`, `!`) |
| `*.psd`, `IMG_????.jpg` | Wildcards: `*` is any text, `?` is one character |
| `ext:pdf`, `ext:jpg;png` | By extension |
| `kind:image` | By kind: folder, file, image, video, audio, document, archive, app, code, pdf, text |
| `size:>100mb`, `size:large`, `size:1mb..10mb` | By size. Windows size words work too |
| `dm:today`, `dm:lastweek`, `dm:7d`, `dm:2024-03` | By date modified |
| `in:~/Documents budget` | Only inside one folder |
| `projects/notes` | A `/` matches the folder path as well |
| `folder:src`, `file:readme` | Only folders, or only files |

- **Filter menu:** the menu at the right of the search box sets the scope
  (This Mac or the current folder). It also has Match Case, Match Full Path,
  and hidden or system files, plus Kind, Date and Size menus that type the
  filter for you.
- **Contents:** "File contents (Spotlight)" in the same menu searches inside
  files instead of names.
- **Results:** each result shows its folder. Press ⌥⌘R, or click the
  location in the Details pane, to open that folder with the file selected.

## Everyday use

| Windows | Here |
|---|---|
| Ctrl+C / X / V | ⌘C / ⌘X / ⌘V. Cut works for files, unlike Finder |
| F2 | F2 renames. The extension is left unselected |
| Delete | Delete (or ⌘⌫) moves to the Trash; ⇧Delete deletes after asking |
| Alt+Enter | ⌘I shows Properties |
| Ctrl+Shift+N | ⇧⌘N makes a new folder |
| Alt+← / Alt+→ / Alt+↑ | ⌘[ / ⌘] / ⌘↑ |
| Ctrl+L | ⌘L lets you type a path, such as `~/Downloads` |
| Ctrl+T, Ctrl+W | ⌘T, ⌘W. Tabs are native Mac window tabs |
| Ctrl+Shift+1…8 | ⌘1…⌘8 switch views (Extra large icons through Content) |
| Alt+P, Alt+Shift+P | ⌥P preview pane, ⌥⇧P details pane |
| — | Space shows Quick Look |

- **Right-click menus:** open with, compress to ZIP, extract, create an
  alias (a shortcut), copy as path, pin to Quick access, open in Terminal,
  share and properties.
- **Drag and drop:** dragging moves an item on the same disk and copies it to
  another disk. Hold ⌥ to copy.
- **Undo:** ⌘Z undoes rename, move, copy, trash and new folder.

Settings (⌘,) has the start folder, default view, hidden items and
extensions, external drives, folders to leave out of the index, and a list
of shortcuts.

## Security and privacy

- **Only file names:** the index holds names, folders, sizes and dates. It
  never stores what's inside your files.
- **Encrypted:** it's saved with AES-256-GCM. The key is in your login
  Keychain.
- **Private:** the index folder is readable only by your account, and it's
  left out of backups.
- **No network:** the app makes no network connections.
- **Signed:** the app is signed with the Hardened Runtime.
- **No shell:** file names are never passed through a shell.

[docs/SECURITY.md](docs/SECURITY.md) has the details, and how to remove
everything the app stored.

## Command-line search: `mfe`

The build also makes `mfe`. It keeps its own index and Keychain key.

```bash
.build-release/release/mfe search "ext:pdf invoice" --limit 20
```

- `mfe build`: builds the index again.
- `mfe search <query> [--in <folder>] [--case] [--limit N]`: searches.
- `mfe bench`: times a fresh build and some sample searches.

## For developers

```bash
scripts/test.sh
```

- **Layout:**
  - `Sources/CFileScan`: a fast C folder scanner (`getattrlistbulk`).
  - `Sources/ExplorerCore`: the index, the search engine, the query parser,
    FSEvents updates and encrypted storage.
  - `Sources/MacFileExplorer`: the app, in SwiftUI with AppKit tables and
    grids.
- **Spec:** [docs/SPEC.md](docs/SPEC.md) lists every Windows Explorer
  feature, how it maps to the Mac, and what's built.
- **`@State` macro:** the macOS 27 SDK makes `@State` a macro that only
  Xcode can expand. Views use `@ViewState`, an alias for the same property
  wrapper, so the app builds with the Command Line Tools alone.
- **Debug snapshots:** debug builds can save pictures of their own windows
  for UI checks. See `Sources/MacFileExplorer/DebugSnapshot.swift`.

### Performance

These figures are for a Mac with about 2.7 million files and folders:

- **Full scan:** 18 seconds.
- **Index memory:** 174 MB.
- **Name searches:** 5 to 110 ms.
- **Filter searches:** 3 to 13 ms.
- **Sorting 1.6 million results:** about half a second.
