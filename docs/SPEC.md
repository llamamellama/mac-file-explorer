# Mac File Explorer — Specification

A file manager for macOS that works like Windows 11 File Explorer, with one big
improvement: instant search for any file name anywhere on the Mac.

This document has three parts:

1. What Windows 11 File Explorer does (the reference).
2. How each feature maps to this app on the Mac, and its status.
3. How the search engine works.

Status key: **Built** = in this version. **Later** = planned, not built yet.
**Skip** = no Mac equivalent, or not worth it.

---

## 1. Windows 11 File Explorer: feature reference

### Window and layout

- **Tabs.** Open many folders in one window. Plus button, Ctrl+T, Ctrl+W.
  Drag a tab out to make a new window. Duplicate tab. Middle-click a folder to
  open it in a new tab (2026 update).
- **Address bar.** Breadcrumbs: each path segment is a button. A chevron next
  to each segment lists its subfolders. Click empty space to type a path.
  Type `~` to go to the user folder (2026 update). F4 opens the history list.
- **Navigation buttons.** Back, Forward, Up, Refresh, and recent locations.
- **Search box.** Searches the current folder and its subfolders. Results
  appear as you type. A Search tab offers filters: kind, date modified, size.
- **Command bar.** New (folder, text document, other), Cut, Copy, Paste,
  Rename, Share, Delete, Sort, View, Filter, and a "..." menu (Undo, Select all,
  Select none, Invert selection, Properties, Options).
- **Navigation pane.** Home, Gallery, OneDrive, Quick access (pinned folders),
  This PC (drives and standard folders), Network, Recycle Bin, and an
  expandable folder tree.
- **Home page.** Quick access folders, Favorites, and Recent files.
- **This PC page.** Standard folders and every drive, with a capacity bar for
  each drive.
- **Details pane.** Thumbnail, name, type, size, dates, sharing and activity.
- **Preview pane.** Shows the content of the selected file.
- **Status bar.** Item count, selected count and size, and two view buttons
  (Details, Large icons).

### Views

- Extra large, Large, Medium and Small icons; List; Details; Tiles; Content.
- Ctrl+Shift+1 to 8 switches views. Ctrl+mouse wheel resizes icons.
- Details view columns: Name, Date modified, Type, Size, plus optional columns
  (Date created, Date accessed, Extension, and many more). Click a header to
  sort, drag to resize or reorder, right-click to choose columns.
- Sort by any column, ascending or descending. Folders sort first.
- Group by: Name, Date modified, Type, Size, or none. Group headers such as
  "Today", "Yesterday", "Earlier this week", "Last month".
- Show or hide: hidden items, file name extensions, item check boxes.
- Compact view (tighter rows). Thumbnails for pictures and videos.

### File operations

- New folder (Ctrl+Shift+N) and new files (text document and others).
- Cut, Copy, Paste. Paste moves cut items. Copy as path (Ctrl+Shift+C).
- Rename (F2). The name is selected without the extension.
- Delete to the Recycle Bin. Shift+Delete deletes forever after a prompt.
- Undo and Redo (Ctrl+Z, Ctrl+Y) for rename, move, copy, delete, new folder.
- Drag and drop to move or copy. Ctrl while dragging copies.
- A progress dialog for copy and move, with pause and cancel.
- A conflict dialog: Replace, Skip, or Compare (keep both).
- Shows which app has a file open when it blocks a delete or move (2026).
- Compress to ZIP (and 7z or TAR). Extract all.
- Open, Open with, Open in new tab, Open in new window, Open in Terminal.
- Pin to Quick access. Create shortcut. Share.
- Properties (Alt+Enter): type, location, size, size on disk, contents count,
  dates, attributes (read-only, hidden), security, previous versions.

### Search

- Searches as you type, scoped to the current folder and its subfolders.
- Uses the Windows Search index, which covers chosen locations only.
- Advanced Query Syntax: `kind:`, `ext:`, `size:`, `datemodified:`,
  `datecreated:`, `name:`, quotes for phrases, `AND`, `OR`, `NOT`.
- Size words: empty (0 KB), tiny (0–10 KB), small (10–100 KB),
  medium (100 KB–1 MB), large (1–16 MB), huge (16–128 MB), gigantic (>128 MB).
- Date words: today, yesterday, this week, last week, this month,
  last month, this year, last year. Exact dates and ranges (`a..b`).
- "Open file location" on a result. Recent searches.
- Joined-up names match split words (2026): "Windows 11 Features" finds
  "Windows11Features".

### Keyboard shortcuts (Windows)

| Action | Windows |
|---|---|
| New window / tab / close tab | Ctrl+N / Ctrl+T / Ctrl+W |
| Address bar | Alt+D, Ctrl+L, F4 |
| Search box | Ctrl+E, Ctrl+F, F3 |
| Back / Forward / Up | Alt+Left / Alt+Right / Alt+Up |
| Refresh | F5 |
| New folder | Ctrl+Shift+N |
| Rename | F2 |
| Properties | Alt+Enter |
| Preview pane / Details pane | Alt+P / Alt+Shift+P |
| Change view | Ctrl+Shift+1…8 |
| Select all | Ctrl+A |
| Delete / Delete forever | Delete / Shift+Delete |
| Undo / Redo | Ctrl+Z / Ctrl+Y |
| Cycle panes | F6 |

---

## 2. Mac mapping and status

Mac conventions win where Windows and Mac disagree on basic keys: Cmd takes
the place of Ctrl, and Option takes the place of Alt.

### Window and layout

| Feature | On the Mac | Status |
|---|---|---|
| Tabs | Native macOS window tabs. Cmd+T, Cmd+W, drag a tab out, "Open in New Tab", middle-click a folder | Built |
| New window | Cmd+N | Built |
| Address bar breadcrumbs | Each segment is a button; the chevron after it lists subfolders | Built |
| Type a path | Click the bar or Cmd+L. Accepts `~`, `~/Downloads`, absolute paths | Built |
| Back, Forward, Up, Refresh | Buttons, plus Cmd+[ / Cmd+] / Cmd+Up / Cmd+R, and a mouse's back and forward buttons | Built |
| Search box | Always visible next to the address bar | Built |
| Command bar | New, Cut, Copy, Paste, Rename, Share, Trash, Sort, View, "..." | Built |
| Navigation pane | Home folder, standard folders, pinned folders, drives, iCloud Drive, Trash | Built |
| Folder tree | Expandable drives and folders in the sidebar | Built |
| This Mac page | Standard folders and drives with capacity bars | Built |
| Home page with recent files | Recent files from Spotlight | Later |
| Details pane | Icon or thumbnail, name, kind, size, dates, location | Built |
| Preview pane | Native Quick Look preview | Built |
| Quick Look | Space bar (Mac addition) | Built |
| Status bar | Item count, selection count and size, view buttons, index status | Built |

### Views

| Feature | On the Mac | Status |
|---|---|---|
| Details view | Native table: sort, resize, reorder; right-click the header to choose columns | Built |
| Columns | Name, Date modified, Type, Size, Date created, Extension; Folder for search results | Built |
| Icon views | Extra large, Large, Medium, Small, List, Tiles, Content | Built |
| Column view (Finder) | Folders from Home (or the top of the drive) down to this one, side by side, each in the list's sort order, watched for changes, hidden and cut items dimmed; click a column to go there; ← and → move between columns. Search results show as a list | Built |
| Thumbnails | Quick Look thumbnails in Medium icons and larger | Built |
| View shortcuts | Cmd+1…8, Cmd+9 for Columns (Cmd+Shift+3/4/5 are Mac screenshot keys) | Built |
| Icon size | Cmd+Plus / Cmd+Minus | Built |
| Group by | None, Name, Type, Date modified, Size | Built |
| Folders first | On by default, like Windows | Built |
| Hidden items | Toggle, Cmd+Shift+. | Built |
| File name extensions | Toggle | Built |
| Item check boxes | Mac multi-select uses Cmd and Shift instead | Skip |

### File operations

| Feature | On the Mac | Status |
|---|---|---|
| New folder | Cmd+Shift+N, then rename in place | Built |
| New text document | New menu | Built |
| Cut / Copy / Paste | Cmd+X / Cmd+C / Cmd+V. Real Cut for files (Finder has none). Works with Finder's clipboard | Built |
| Copy as path | Cmd+Option+C. Paths that aren't plain are quoted for Terminal | Built |
| Rename | F2, Cmd+Shift+Return or the menu. Selects the name without the extension. Tab and Shift+Tab save and rename the next or previous item. A name that's taken keeps the typed text for editing | Built |
| Batch rename | F2 with several selected: rules in order (replace text or a pattern, change case, add text, number, new name and number, add a date, remove characters), a preview of every name, and no rename while any name is empty, has / or :, is too long (255 UTF-16 units), clashes, is taken or would start with a dot. Patterns use POSIX regular expressions, as `regex:` does, so none can freeze the window. Each item is renamed straight to its new name with an exclusive rename that never replaces anything; items inside a renamed folder go first; a cycle of swaps moves one item aside under a hidden name that keeps its old one. Any failure puts every name back, and anything that can't be is listed. An encrypted journal of each batch lets the next launch offer to put back one cut off by a crash. Runs off the main thread. One undo step; items moved or renamed since keep their names | Built |
| Duplicate | Cmd+D and the context menu: "Name - Copy" next to the original | Built |
| Delete | Delete key or Cmd+Delete moves to Trash (asks for 20+ items or several search results). Shift+Delete or Shift+Cmd+Delete deletes forever after a prompt | Built |
| Undo / Redo | Cmd+Z / Shift+Cmd+Z for rename, move, copy, trash, new folder | Built |
| Drag and drop | Move on the same disk, copy across disks; hold Option to copy | Built |
| Progress for copy and move | Bytes done, speed and time left, with Stop. Copies use copyfile(3): APFS clones when possible, links copied as links, Stop removes the unfinished copy | Built |
| Keep going past errors | A file that can't be copied is skipped; the end shows the list, with Copy List. A move to another drive removes the original only if every file arrived | Built |
| Folder sizes | Size column for folders and packages, totaled from the index (no disk reads). "≥" when part is unreadable, "—" when none is | Built |
| Conflict dialog | Keep Both (default), Replace, Skip, Stop, "Apply to all", with both items' size and date. Replace trashes the old item only after the new one is in place | Built |
| Compress / Extract | ZIP (via `ditto` or `zip`), including items from several folders; Extract All. Stop cancels | Built |
| Open, Open with, Open in Terminal | Context menu. Opening a program macOS won't check, or more than 15 items, asks first | Built |
| Open file location | For search results | Built |
| Pin to Quick access | Context menu and sidebar | Built |
| Finder tags | Colored dots after names; Tags submenu (check, dash for some, New Tag…, Remove All Tags) in the context menu, and in File. Written to the item itself (a link's own tags, never its target's) with every tag's color kept, from what's on disk at that moment, off the main thread; one undo step; a sidebar section of tags in use (from Spotlight) | Built |
| Cloud files | iCloud Drive and File Provider apps (OneDrive, Dropbox …): a cloud mark on files only in the cloud (SF_DATALESS, also through a symbolic link), Download Now (for a folder, every cloud-only file in it), Remove Download (only for files their service reports fully uploaded with no conflicts; for a folder, each file). Quick Look, copies and moves to another drive ask before downloading; thumbnails, the Preview pane and Properties' totals never download (a per-thread "don't materialize" I/O policy) | Built |
| Create shortcut | Makes a Finder alias | Built |
| Share | Native share menu | Built |
| Properties | Cmd+I: kind, location, size, size on disk, contents, dates, owner, permissions, Locked and Hidden | Built |
| Show which app holds a file | Needs `lsof`, slow | Later |
| Previous versions | Time Machine | Skip |

### Search (the key improvement)

| Feature | On the Mac | Status |
|---|---|---|
| Search every file name on the Mac | Own index of the whole disk, like "Everything" on Windows | Built |
| Results as you type | Typically under 50 ms for millions of files | Built |
| Where each file is | Folder column with the full path; "Open File Location" | Built |
| Scope | "This Mac" or "This folder" (and its subfolders) | Built |
| Keeps itself up to date | macOS FSEvents; catches changes made while the app was closed | Built |
| Starts fast | Index saved to disk and reloaded at launch | Built |
| Filters | `ext:`, `kind:`, `size:`, `dm:`/`datemodified:`, `dc:`/`datecreated:`, `folder:`, `file:`, `in:` (quoted values allowed) | Built |
| Filter menus | Kind, Date modified, Date created, Tag, Size menus that insert the filter for you | Built |
| Tags | `tag:` (`;` for any of several, `-tag:` to leave out, `*` and `?` in names, a quoted name taken as it is). Spotlight lists the tagged files (asked asynchronously with a 10-second limit and the search's cancel; its answer kept for 5 seconds; a warning if it's incomplete; `\"` for a quote mark in a quoted name); the search marks them in a bitmap, so tags combine with every other word and filter | Built |
| Operators | Words are AND; `OR` or `|`; `-word` or `NOT word`; `"exact phrase"`; parentheses group, and NOT applies to a whole group. Expanded to at most 64 AND groups | Built |
| Patterns | `regex:` with POSIX extended syntax plus `\d \w \b`; no back-references, so no pattern can make search hang | Built |
| Wildcards | `*` and `?` match the whole name, e.g. `*.pdf`, `IMG_????.jpg` | Built |
| Path search | A term with `/` matches the full path, e.g. `projects/report` | Built |
| Joined-up names | Each word matches separately, in any order | Built |
| Word beginnings | As in Windows, a word matches where a word in the name starts: after a space or symbol, between letters and digits ("IMG2024"), or at a capital ("floorPlan"). Match Inside Words turns this off. Japanese and Chinese text matches anywhere | Built |
| Japanese and accented names | Unicode normalization, case, width and accent folding ("deja" finds "déjà"; が stays distinct from か). Match Case also tries the decomposed form macOS stores | Built |
| Ranking | The whole name first, then names that start with the term, then names where a word starts with it ("Test plan", "unit-tests", "MyTestCase"). With Match Inside Words, those matches ("latest") come last. Within each, your own files come before system files | Built |
| Highlighting | Search words are bold in the Name column; hover a name to see it in full | Built |
| Search file contents | Spotlight, as a separate mode | Built |
| Recent searches | Search menu: the last 15, kept on this Mac; Clear Recent Searches | Built |
| Saved searches | Save Search… puts it in the sidebar | Built |
| Group by folder | Sort › Group by Folder: a header per folder, best match first; double-click a header to open it. Up to 50,000 results | Built |
| Search from any app | A system hot key, ⌃⌥Space by default (Settings › General). Needs no Accessibility permission | Built |
| Jump to folder or command | ⇧⌘P: folders from the index as you type (exact names, then names that start with it, shallower first), typed paths (`~/Pro`), and every menu-bar command with its shortcut, read from the menus themselves; `>` lists only commands | Built |

### Languages

| Feature | On the Mac | Status |
|---|---|---|
| Languages | English, 繁體中文（台灣）, 日本語, 한국어, Español (España), Español (Latinoamérica), Français. Apple's macOS terms for Mac things, Windows 11 terms for Windows-only ones. See [LOCALIZATION.md](LOCALIZATION.md) | Built |
| Choosing a language | Welcome screen and Settings › General; starts in English; restarts the app to switch | Built |
| macOS's own text | Menus, file kinds, folder names (デスクトップ), dates and sizes follow the app's language | Built |
| Permission prompts | The folder explanations macOS shows are translated (InfoPlist.strings) | Built |
| Search words | `ext:`, `kind:`, `dm:` and the rest stay English in every language | Built |
| Installer window | The steps drawn in the .dmg window are English only | Later |

### Settings

| Setting | Status |
|---|---|
| Start location, default view, hidden items, extensions | Built |
| Index status, rebuild, excluded folders, include external drives | Built |
| Full Disk Access check with a button to open System Settings | Built |
| Default search options (hidden files, system files) | Built |
| Keyboard shortcut list | Built |
| Welcome screen on first launch | Built |

---

## 3. Search engine design

### Why not Spotlight

Finder search uses Spotlight. Spotlight skips system folders, hidden files,
many developer folders, and anything the user excluded. Its results hide the
folder path until you click a file. So people can't find files they know exist.

This app builds its own name index of the whole disk instead, the way the
Windows tool "Everything" does.

### How the index is built

- A C scanner lists each folder with `getattrlistbulk`. One system call
  returns name, type, size, modified date and flags for many entries.
- Eight threads scan folders in parallel.
- It does not follow symbolic links. It does not cross into other disks,
  so `/System/Volumes/Data` is not scanned twice. External drives are optional.
- Every name is stored twice in large byte buffers: once as typed, and once
  "folded" (Unicode NFC, lowercase, full-width to half-width).
- Each entry is 32 bytes: parent, name offsets, size, modified date, type and
  flags. Folders keep the range of their children instead of a size.

### How a search runs

1. The query is parsed into terms and filters.
2. The longest plain term is found with `memmem` across the whole folded
   buffer, split across all CPU cores. This finds candidates very quickly.
3. Each candidate is checked against the other terms, filters and scope.
4. Results are scored by how the name matches (whole name, start of the
   name, start of a word, inside a word), then by whether the file is in a
   user folder or a system folder. Every place the term appears in a name
   counts, so "latest test.txt" ranks as a word match.

### How it stays current

- An FSEvents stream watches `/`. When a folder changes, the app re-lists that
  folder and updates the index in place.
- The last event ID is saved with the index. At the next launch the app
  replays every change since then, so the index is current within seconds.
- If macOS says events were lost, the app rebuilds the index in the background.
- The open folder has its own watchers. A vnode source reloads it at once
  when entries are added, removed or renamed. An FSEvents stream on that
  folder also reloads it when a file inside changes in place, such as a
  growing download, so sizes and dates on screen stay correct.
- The index stores each item's modified and created dates (40 bytes an
  entry), so `dm:` and `dc:` filter and sort without touching the disk.

### Permissions

macOS protects some folders. Without Full Disk Access:

- **Folders macOS asks about** (Desktop, Documents, Downloads, iCloud Drive,
  `~/Library/CloudStorage` for OneDrive and the like, external drives): an
  open call on these waits until the user answers a prompt. So the first
  scan leaves them out. After the welcome screen, a separate queue scans
  them one at a time, and nothing else waits for the answer. File-change
  updates skip them until then.
- **Other apps' data** (`~/Library/Containers`, `~/Library/Group Containers`):
  skipped, since reading them prompts once per app.
- **Mail, Messages, Safari data:** macOS refuses these without asking; they
  are marked unreadable.

The app checks for Full Disk Access and offers a button that opens the right
System Settings page. It never asks for it on its own.

### Ranking of cloud folders

iCloud Drive and `~/Library/CloudStorage` sit inside `~/Library`, which is
otherwise ranked as system files. These two are ranked as the user's own
files.

### Security

See [SECURITY.md](SECURITY.md). In short:

- the index is saved encrypted with AES-256-GCM, with the key in the
  Keychain;
- the folder and file are private (0700 and 0600) and excluded from backups;
- the app is signed with the Hardened Runtime;
- it makes no network connections;
- file names never go through a shell.
