# Mac File Explorer

A native Mac file browser that works like Windows File Explorer. It has
tabs, an address bar with breadcrumbs, a command bar, a navigation pane, and
Details and icon views.

Its main feature is search. Type part of a name and it finds every matching
file and folder on the Mac in milliseconds, with the folder each one is in.
Finder's Spotlight search skips system folders, hidden files and much more,
and hides where files are.

New to the app? Read the [user guide](docs/USER-GUIDE.md). It covers every
search word and filter, with examples, plus everyday file tasks and
shortcuts.

## Download

**[Download Mac File Explorer](https://github.com/llamamellama/mac-file-explorer/releases/latest/download/Mac-File-Explorer.dmg)**
for a Mac with Apple silicon (M1 or later) and macOS 14 Sonoma or newer.

This link always gets the newest version. The
[Releases page](https://github.com/llamamellama/mac-file-explorer/releases)
lists every version and what changed.

**Languages:** English, 繁體中文（台灣）, 日本語, 한국어, Español (España),
Español (Latinoamérica) and Français. Pick one in the welcome screen or in
Settings › General; the app starts in English.

## Install

1. Open `Mac-File-Explorer.dmg` from your Downloads folder. A window shows
   the app, the Applications folder and an arrow between them.
2. Drag **Mac File Explorer** onto **Applications**.
3. Eject the "Mac File Explorer" disk in the Finder sidebar. You can then
   delete the `.dmg`.
4. Open Mac File Explorer from the Applications folder, or with Spotlight.

**The first open:** this version isn't signed with an Apple Developer ID,
so macOS says it can't check the app. Approve it only for a copy you
downloaded from this project's Releases page.
- **macOS 15 or later:** click **Done**. Then open System Settings ›
  Privacy & Security, scroll down, and click **Open Anyway** next to Mac
  File Explorer within an hour. You may need to enter your password.
- **macOS 14:** Control-click the app in Applications, choose **Open**, then
  click **Open**.

**Check your copy (optional):** each release lists the installer's SHA-256
checksum. In Terminal, this prints the checksum of your copy to compare:

```bash
shasum -a 256 ~/Downloads/Mac-File-Explorer.dmg
```

**Updating:** choose **Mac File Explorer › Check for Updates…** to see your
version and open the Releases page. Download the new installer and drag the
app onto Applications again, then choose **Replace**. Each new version needs
the first-open approval again. A build signed with a Developer ID and
notarized by Apple opens without the warning (see "Building" below).

### The first launch

The welcome screen starts with **Give search access to your files**:

1. **Allow Full Disk Access (recommended).** Click **Open Full Disk Access
   Settings**, turn on Mac File Explorer in the list, then come back. The
   welcome screen shows **Allowed** once it's on. If it doesn't, quit and
   reopen the app. Search then covers every file, and macOS doesn't ask about
   each folder.
2. **Or answer the folder questions.** Click **Continue Without Full Disk
   Access**. macOS then asks about Desktop, Documents, Downloads and cloud
   folders such as iCloud Drive. Click **Allow** for each, or those folders
   can't be searched.

The index builds in about 20 to 60 seconds, and the status bar shows the
progress. After that the app loads its saved index at launch and keeps it up
to date as files change.

Until Full Disk Access is on, an orange bar above the file list says that
search can't see some files, with a button to allow it. **Not Now** hides it
until the next launch. Settings › Search & Index also shows whether it's on.

Each new build signed ad hoc is a new app to macOS. So Full Disk Access
and the folder answers have to be given again after an update.

## Building

You need macOS 14 or later and the Xcode Command Line Tools
(`xcode-select --install`). The full Xcode app isn't needed.

```bash
git clone https://github.com/llamamellama/mac-file-explorer.git
cd mac-file-explorer
```

To build the installer, `dist/Mac-File-Explorer.dmg` (this also builds
the app):

```bash
scripts/make-dmg.sh
```

To build only the app, `dist/Mac File Explorer.app`:

```bash
scripts/build-app.sh
```

```bash
open "dist/Mac File Explorer.app"
```

`make-dmg.sh` also writes `Mac-File-Explorer.dmg.sha256`, the checksum
for the release notes.

**Releases:** pushing a tag such as `v1.1` makes GitHub Actions test, build
and publish the release. [docs/RELEASING.md](docs/RELEASING.md) has the
steps.

**For other Macs:** with your own Apple Developer ID (from the Apple
Developer Program), set `SIGN_IDENTITY` to sign the app and the installer.
Also set `NOTARY_PROFILE` to have Apple notarize it. Save the profile first
with `xcrun notarytool store-credentials`. These two settings haven't been
tested yet.

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=notary scripts/make-dmg.sh
```

## Searching

Press ⌘F (or click the search box) and type. Results appear as you type.

| Type | Finds |
|---|---|
| `report` | Names with a word starting with "report", anywhere on the Mac: "Quarterly Report.pdf", "report-draft", "MonthlyReport" |
| `tax 2024` | Both words, in any order |
| `"annual report"` | The exact phrase |
| `invoice \| receipt` or `invoice OR receipt` | Either word |
| `photo -thumb` | "photo" but not "thumb" (also `NOT`, `!`) |
| `(invoice OR receipt) 2024` | Parentheses group words |
| `*.psd`, `IMG_????.jpg` | Wildcards: `*` is any text, `?` is one character |
| `ext:pdf`, `ext:jpg;png` | By extension |
| `kind:image` | By kind: folder, file, image, video, audio, document, archive, app, code, pdf, text |
| `size:>100mb`, `size:large`, `size:1mb..10mb` | By size. Windows size words work too |
| `dm:today`, `dm:lastweek`, `dm:7d`, `dm:2024-03` | By date modified |
| `dc:thismonth`, `dc:2023`, `dc:2024-01..2024-06` | By date created |
| `in:~/Documents budget`, `in:"~/Work Files"` | Only inside one folder. Quote a folder name with spaces |
| `projects/notes` | A `/` matches the folder path as well |
| `folder:src`, `file:readme` | Only folders, or only files |
| `regex:^IMG_\d{4}` | A pattern (regular expression) for the name |
| `tag:red`, `tag:"Project X"`, `-tag:done` | By Finder tag (asks Spotlight, since the index keeps names, not tags) |

- **Word beginnings:** as in Windows, a word matches where a word in the
  name starts, so "plan" finds "Site Plan.pdf" but not "explanation". Turn
  on **Match Inside Words** to match anywhere. Japanese and Chinese text
  always matches anywhere, since those names have no spaces.
- **Filter menu:** the menu at the right of the search box sets the scope
  (This Mac or the current folder). It also has Match Inside Words, Match
  Case, Match Full Path, and hidden or system files, plus Kind, Date, Tag and
  Size menus that type the filter for you.
- **Accents:** capital letters and accents don't matter, so "deja" finds
  "Déjà vu". Match Case matches both exactly.
- **Bold words:** the matched words are bold in the Name column, and the
  best matches come first. **Sort › Group by Folder** puts the results under
  a header for each folder.
- **Recent and saved searches** are in the search menu. A saved search
  appears in the sidebar.
- **From any app:** press ⌃⌥Space to bring up search. Settings › General
  changes or turns off the shortcut.
- **Contents:** "File contents (Spotlight)" in the same menu searches inside
  files instead of names.
- **More:** the [user guide](docs/USER-GUIDE.md) lists every date word,
  size word and kind, and what to check when a file doesn't show up.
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
| Ctrl+Shift+1…8 | ⌘1…⌘8 switch views (Extra large icons through Content); ⌘9 is Finder-style Columns |
| Alt+P, Alt+Shift+P | ⌥P preview pane, ⌥⇧P details pane |
| — | Space shows Quick Look |
| — | ⌘D duplicates the selection, as "Name - Copy" |
| Tab while renaming | Saves and renames the next item |
| Mouse back and forward | Go back and forward |

- **Jump anywhere:** ⇧⌘P lists folders as you type their name, and every
  menu command with its shortcut. Return goes there or runs it.
- **Rename many at once:** select several items and press F2. Rules
  (replace, change case, add text, numbers or dates, remove characters)
  show every new name before anything changes, and ⌘Z puts them all back.
- **Tags:** Finder's tags show as colored dots, and right-click › Tags adds
  or removes them. The sidebar lists your tags.
- **iCloud Drive and OneDrive:** files that are only in the cloud show a
  cloud mark. Right-click › Download Now or Remove Download. Previews ask
  before they download a file.
- **Right-click menus:** open with, compress to ZIP, extract, create an
  alias (a shortcut), copy as path, pin to Quick access, open in Terminal,
  share and properties.
- **Drag and drop:** dragging moves an item on the same disk and copies it to
  another disk. Hold ⌥ to copy.
- **Undo:** ⌘Z undoes rename, move, copy, trash and new folder.
- **Folder sizes:** the Size column shows each folder's total, from the
  index, at once.
- **Copies:** progress shows the speed and time left. A file that can't be
  copied is skipped and listed at the end, instead of stopping the job.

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
- **No network:** the app's code makes no network connections. Check for
  Updates only opens the Releases page in your browser, and only when you
  ask.
- **Hardened Runtime:** the app is protected against code injection. It's
  signed ad hoc for now, which doesn't prove who made it; see "Install".
- **No shell:** file names are never passed through a shell.
- **Honest names:** names that try to pass an app off as a document are
  shown as they really are. Opening a program macOS won't check asks first.

[docs/SECURITY.md](docs/SECURITY.md) has the details, and how to remove
everything the app stored. [docs/SECURITY-AUDIT.md](docs/SECURITY-AUDIT.md)
is the audit and what was fixed.

## Command-line search: `mfe`

`mfe` is a developer tool for the search engine. It isn't part of the app.
It builds its index in memory each time and never saves it or uses the
Keychain, so it leaves no list of file names behind.

```bash
swift build -c release --build-path .build-release --product mfe
```

```bash
.build-release/release/mfe search "ext:pdf invoice" --limit 20
```

- `mfe build`: scans the disk and reports the time and size.
- `mfe search <query> [--in <folder>] [--case] [--limit N]`: searches.
- `mfe bench`: times a fresh build and some sample searches.
- `mfe check [words…]`: builds the index, runs each search, and confirms
  every result's name contains the word, in every sort order.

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
- **Index memory:** 195 MB.
- **Name searches:** 5 to 110 ms.
- **Filter searches:** 3 to 13 ms.
- **Sorting 1.6 million results:** about half a second.

## Translations

The English text in the code is the source. Each language is a
`Localization/<language>.lproj` folder that `scripts/build-app.sh` copies
into the app. [docs/LOCALIZATION.md](docs/LOCALIZATION.md) explains how to
add text, change a translation or add a language. `scripts/test.sh` fails if
any text is missing from any language.

## License

MIT. See [LICENSE](LICENSE).
