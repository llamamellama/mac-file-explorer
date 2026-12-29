# Mac File Explorer user guide

Mac File Explorer is a file browser for the Mac that works like Windows File
Explorer. Its main feature is search: type part of a file's name and it finds
the file anywhere on your Mac in a split second, and shows you the folder it's in.

This guide covers:

1. [Getting started](#getting-started)
2. [Finding files](#finding-files)
3. [Search words and filters](#search-words-and-filters)
4. [Searching by date](#searching-by-date)
5. [Search examples](#search-examples)
6. [Working with search results](#working-with-search-results)
7. [When a file doesn't show up](#when-a-file-doesnt-show-up)
8. [Browsing and managing files](#browsing-and-managing-files)
9. [Jumping to a folder or command](#jumping-to-a-folder-or-command)
10. [Renaming many items at once](#renaming-many-items-at-once)
11. [Tags](#tags)
12. [Files in iCloud Drive and OneDrive](#files-in-icloud-drive-and-onedrive)
13. [Views and panes](#views-and-panes)
14. [Keyboard shortcuts](#keyboard-shortcuts)
15. [Settings](#settings)
16. [Privacy](#privacy)
17. [Common questions](#common-questions)

## Getting started

It needs a Mac with Apple silicon (M1 or later) and macOS 14 Sonoma or newer.
[Download it here](https://github.com/llamamellama/mac-file-explorer/releases/latest/download/Mac-File-Explorer.dmg).
The [README](../README.md#install) has the install steps.

**Language:** the app starts in English. To use 繁體中文（台灣）, 日本語,
한국어, Español (España), Español (Latinoamérica) or Français, choose it from
the **Language** menu at the top right of the welcome screen, or later in
Settings › General. The app restarts in that language, including its menus.

The first time you open it, the welcome screen asks you to **give search
access to your files**. Pick one of the two ways:

1. **Allow Full Disk Access (recommended).** Click **Open Full Disk Access
   Settings**. In the list that opens, turn on Mac File Explorer. If it isn't
   there, click **+** and choose it in Applications. Come back to the
   welcome screen: it shows **Allowed**. If it still says "Not allowed yet",
   quit and reopen the app. Then click **Get Started**. Search can now see
   every file, including Mail attachments and other app data, and macOS
   won't ask about folders.
2. **Or answer the folder questions.** Click **Continue Without Full Disk
   Access**. macOS asks whether the app may see your Desktop, Documents,
   Downloads and cloud folders such as iCloud Drive and OneDrive. Click
   **Allow** for each, or those folders can't be searched.

The app then reads the names of every file on your Mac. This takes about 20
to 60 seconds. The status bar at the bottom shows the progress. After that,
the app opens with its saved list of file names and keeps it up to date as
files change. You don't have to wait again.

**The orange bar:** until Full Disk Access is on, an orange bar above the
file list says search can't see some of your files. Click **Allow Full Disk
Access…** to turn it on, or **Not Now** to hide the bar until the next time
you open the app. To stop the reminder for good, click the **…** button at
its right and choose **Don't Remind Me Again**. Settings › Search & Index
always shows whether Full Disk Access is on.

## Finding files

Press **⌘F** (or click the search box at the top right) and start typing.
Results appear as you type. Press **Esc** to clear the search and go back to
the folder you were in.

**How words match.** A word matches where a word in the name starts, the same
as Windows:

- `plan` finds "Site Plan.pdf", "plan-v2.docx" and "FloorPlan.dwg".
- `plan` doesn't find "explanation.txt", because "plan" is inside that word.

Word starts are after a space or punctuation, where letters meet numbers
("Report2024"), and at a capital letter inside a word ("FloorPlan"). To
match text anywhere inside a name, turn on **Match Inside Words** in the
search menu (the button at the right of the search box). Japanese and
Chinese names always match anywhere, since they have no spaces.

**Capital letters and accents don't matter**: `deja` finds "Déjà vu.mp3". Turn
on **Match Case** to match capitals and accents exactly. Japanese kana with
and without voicing marks stay different: が doesn't match か.

**Best matches come first.** An exact name beats one that starts with your
words, which beats one with your words further in. Your own files come
before system files. The matched words are shown in bold.

## Search words and filters

Combine any of these in one search. Separate them with spaces.

### Words

| Type | Finds |
|---|---|
| `invoice` | Names with a word starting with "invoice" |
| `tax 2024` | Names with both words, in any order |
| `"annual report"` | The exact phrase, in that order |
| `invoice OR receipt`, `invoice \| receipt` | Either word |
| `photo -thumb`, `photo NOT thumb`, `photo !thumb` | "photo" but not "thumb" |
| `(invoice OR receipt) 2024` | Parentheses group words: either word, and 2024 |
| `report -(draft OR old)` | NOT before parentheses leaves out every word inside |
| `*.psd` | Wildcard: `*` stands for any text |
| `IMG_????.jpg` | Wildcard: `?` stands for exactly one character |

### Filters

A filter is a word, a colon and a value, with no space after the colon:
`ext:pdf`. Put a `-` in front of a filter to exclude matches: `-ext:tmp`.

| Filter | Finds | Examples |
|---|---|---|
| `ext:` | By file extension. Separate several with `;` | `ext:pdf`, `ext:jpg;png;heic` |
| `kind:` | By kind of file (see the list below) | `kind:image`, `kind:video` |
| `size:` | By size (see below) | `size:>100mb`, `size:large`, `size:1mb..10mb` |
| `dm:` or `datemodified:` | By date modified (see [Searching by date](#searching-by-date)) | `dm:today`, `dm:lastweek` |
| `dc:` or `datecreated:` | By date created | `dc:thismonth`, `dc:2023` |
| `in:` | Only inside one folder. `~` means your home folder | `in:~/Documents`, `in:"~/Work Files"` |
| `folder:` | Only folders, optionally with a name | `folder:taxes` |
| `file:` | Only files, optionally with a name | `file:readme` |
| `name:` | The word must be in the name (the default) | `name:budget` |
| `path:` | The word can be anywhere in the folder path | `path:clients` |
| `regex:` | A pattern (regular expression) for the name. Quote it if it has spaces | `regex:^IMG_\d{4}\.jpg$` |
| `tag:` | By Finder tag. Separate several with `;` for any of them; quote names with spaces. See [Tags](#tags) | `tag:red`, `tag:"Project X"`, `-tag:done` |
| A `/` in a word | Matches folder and file name together | `projects/notes`, `2024/receipt` |

**Kinds for `kind:`**

| Kind | Includes |
|---|---|
| `folder` | Folders |
| `file` | Anything that isn't a folder |
| `image` | jpg, png, heic, gif, tiff, raw camera files, svg, psd, webp and more |
| `video` | mp4, mov, m4v, avi, mkv, wmv, webm and more |
| `audio` | mp3, m4a, wav, aiff, flac, ogg and more |
| `document` | pdf, Word, Excel, PowerPoint, Pages, Numbers, Keynote, txt, csv, md and more |
| `pdf` | PDF files |
| `text` | txt, md, log, rtf, csv |
| `archive` | zip, rar, 7z, tar, gz, dmg, iso and more |
| `app` | Apps |
| `code` | Program source files: swift, py, js, html, json and more |

Everyday words work too: `kind:photo`, `kind:music`, `kind:movie`, `kind:doc`,
`kind:program`.

**Patterns for `regex:`** use the standard extended syntax, plus `\d` (a
digit), `\w` (a letter or digit) and `\b` (a word edge). `^` is the start of
the name and `$` the end. Capital letters don't matter unless Match Case is
on. Patterns don't ignore accents, and back-references such as `\1` aren't
supported. For most searches, plain words and `*` are simpler.

**Sizes for `size:`**

- Words, as in Windows: `empty` (0 KB), `tiny` (up to 10 KB), `small` (10 to
  100 KB), `medium` (100 KB to 1 MB), `large` (1 to 16 MB), `huge` (16 to
  128 MB), `gigantic` (over 128 MB).
- Comparisons: `size:>100mb`, `size:<1kb`, `size:>=2gb`.
- Ranges: `size:10mb..50mb`.
- Units: `kb`, `mb`, `gb`, `tb`. A plain number means bytes.
- Size filters apply to files. Folders have no size here.

### The search menu

The button at the right end of the search box opens a menu with:

- **Search in:** **This Mac (every file)** or **Current folder and
  subfolders**.
- **Look at:** **File and folder names**, or **File contents (Spotlight)** to
  search inside files instead. Contents search uses macOS Spotlight, so it's
  slower and only finds files Spotlight has indexed.
- **Match Case**, **Match Inside Words**, **Match Full Path** (words can match
  anywhere in the file's path, not just its name), **Include Hidden Files**,
  and **Include System and Library Files**.
- **Kind**, **Date Modified**, **Date Created**, **Tag** and **Size** menus,
  which type a filter into the search box for you.
- **Recent Searches**, your last 15 searches, and **Save Search…** (see
  below).
- **Search Tips…**, a short version of this section.

### Recent and saved searches

- **Recent Searches** in the search menu lists what you searched for lately.
  A search goes on the list once you open a result or leave it in place
  for a few seconds. **Clear Recent Searches** empties it. The list stays on
  this Mac.
- **Save Search…** keeps the current search in the sidebar under **Saved
  searches**. Click it to run it again. Right-click it to remove it. A
  search limited to the current folder remembers that folder.

### Search from any app

Press **⌃⌥Space** (Control-Option-Space) in any app. Mac File Explorer comes
to the front with the search box ready. Change the shortcut or turn it off
in Settings › General › **Search from any app**. If another app already uses
the shortcut, Settings says so; pick another one.

## Searching by date

`dm:` searches by the date a file was last changed. `dc:` searches by the date
it was created, which for a download or a copied file is usually the day it
arrived on your Mac. Both use the same date words.

| Type | Means |
|---|---|
| `today`, `yesterday` | That day |
| `thisweek`, `lastweek` | That calendar week |
| `thismonth`, `lastmonth` | That calendar month |
| `thisyear`, `lastyear` | That calendar year |
| `24h`, `7d`, `2w`, `3m`, `1y` | Within the last 24 hours, 7 days, 2 weeks, 3 months or 1 year |
| `2024`, `2024-03`, `2024-03-15` | A year, a month or a day |
| `3/15/2024`, `2024/03/15`, `15.3.2024` | A day in other formats |
| `>2024-01-01`, `<2023` | After or before a date |
| `>=2024-01-01`, `<=2024-06` | On or after, on or before |
| `2024-01..2024-06` | From the first date to the end of the second |

Examples: `dm:today`, `dc:lastmonth`, `dm:>2025-06-01`, `dc:2022..2023`.

## Search examples

| To find | Type |
|---|---|
| The PDF you saved last week | `ext:pdf dm:lastweek` |
| Photos from summer 2024 | `kind:image dc:2024-06..2024-08` |
| Files you downloaded today | `in:~/Downloads dc:today` |
| Big videos taking up space | `kind:video size:>1gb` |
| A spreadsheet called budget, but not the drafts | `budget ext:xlsx -draft` |
| Anything about the Smith project from this year | `smith dm:thisyear` |
| A folder called Taxes | `folder:taxes` |
| Today's screenshots | `screenshot dc:today` |
| Word or PDF contracts | `contract ext:docx;pdf` |
| Files in Documents that haven't changed since 2020 | `in:~/Documents dm:<2020` |
| Notes inside any folder named projects | `projects/notes` |

## Working with search results

- **The Folder column** shows where each file is.
- **Open the folder:** select a result and press **⌥⌘R** (Open File
  Location), or right-click and choose **Open File Location**. The folder
  opens with the file selected.
- **Sort:** click a column heading. Click **Relevance** (or choose it in
  Sort) to go back to best matches first.
- **Group by folder:** choose **Sort › Group by Folder** to show the results
  under a header for each folder, like a tree. The folder with the best match
  comes first. Double-click a header to open that folder. Grouping works for
  up to 50,000 results; past that the list stays flat.
- **Act on results** as you would on files in a folder: open, copy, cut,
  drag, compress, rename or move to the Trash. Moving several results to
  the Trash asks first.
- **Copy results with the same name into one folder** and each one is kept:
  the second becomes "name (2)", the third "name (3)". None replaces
  another.
- **Results stay current.** When files change on disk, the list updates by
  itself, unless you have something selected or typed in the last few
  seconds. Press **⌘R** to update it at once.
- **Details pane (⌥⇧P):** size, dates and full path of the selected result.

## When a file doesn't show up

Check these in order:

1. **Word beginnings.** `port` won't find "report". Type the start of a word,
   or turn on **Match Inside Words**.
2. **Hidden or system files.** Files whose names start with a dot, and files
   in Library and system folders, are left out unless you turn on **Include
   Hidden Files** or **Include System and Library Files** in the search menu.
3. **Scope.** The search menu may be set to **Current folder and
   subfolders** instead of **This Mac (every file)**.
4. **A filter is too narrow.** Remove filters one at a time.
5. **Folder access.** If you clicked **Don't Allow** when macOS asked about
   a folder, that folder can't be searched. Turn on Full Disk Access (see
   [Getting started](#getting-started)), or allow the app under System
   Settings › Privacy & Security › Files and Folders.
6. **External drives** are searched only when **Include external drives** is
   on in Settings › Search & Index.
7. **Left out on purpose.** Settings › Search & Index lists folders not to
   index.
8. **Network drives and servers** aren't indexed, so name search doesn't
   cover them. Open the server and browse its folders instead.
9. **Words inside a file.** Name search looks only at names. Choose **File
   contents (Spotlight)** in the search menu to look inside files.

## Browsing and managing files

The sidebar has **Quick access** (your main folders, plus any you pin),
**iCloud Drive**, **This Mac** with your drives, your **Tags**, and the
**Trash**.
Right-click a folder and choose **Pin to Quick Access** to add it.

The address bar at the top shows where you are. Click any part to go there,
or the arrow next to a part to jump to a folder inside it. Press **⌘L** to type
a path, such as `~/Downloads` or `/Applications`.

### Windows keys and their Mac equivalents

| Windows | Here |
|---|---|
| Ctrl+C / Ctrl+X / Ctrl+V | ⌘C / ⌘X / ⌘V. Cut and paste works for files, unlike in Finder |
| Enter | Return opens the selected item |
| F2 | F2 renames. The extension isn't selected, so you can't change it by accident |
| Delete | Delete or ⌘⌫ moves to the Trash |
| Shift+Delete | ⇧Delete deletes permanently, after asking |
| Alt+Enter | ⌘I shows Properties |
| Ctrl+Shift+N | ⇧⌘N makes a new folder |
| Alt+← / Alt+→ / Alt+↑ | ⌘[ / ⌘] / ⌘↑ |
| Ctrl+L | ⌘L to type a path |
| Ctrl+T / Ctrl+W | ⌘T / ⌘W for tabs |
| F5 | F5 or ⌘R refreshes |

Space shows a Quick Look preview of the selected file, as in Finder.

**Renaming:** while you rename, press **Tab** to save and rename the next
item, or **⇧Tab** for the one before, as in Windows. If the name is already
taken, the app says so and keeps what you typed, so you can fix it.

**Mouse buttons:** the back and forward buttons on a mouse go back and
forward, as in a browser.

### Right-click menu

Right-click a file or folder for: Open, Open With, Open File Location (in
search results), Download Now and Remove Download (for cloud files), Cut,
Copy, Paste into Folder, Rename (or Rename Items… for several), Move to Trash,
Delete Permanently, Compress to ZIP File, Extract All (for archives), Create
Shortcut (Alias), Copy as Path, Pin to Quick Access, Share, Tags, Open in
Terminal, Show in Finder and Properties.

**New** in the toolbar makes a new folder or a new text document.

### Folder sizes

The **Size** column shows how much each folder holds, added up from the
index, so it appears at once even for huge folders. It updates as files
change.

- **≥ 12 GB** means "at least": macOS kept part of the folder private, so the
  real size is larger. Allow Full Disk Access to see all of it.
- **—** means macOS hasn't let the app read the folder yet.
- A blank size means the index doesn't cover that folder, such as a network
  drive or a folder you left out of the index.
- Sort by Size to find what takes up space.

### Copying, moving and replacing

- **Drag and drop** moves an item to another folder on the same drive and
  copies it to another drive. Hold **⌥** while dragging to copy instead.
- **When a name is already taken**, a dialog asks what to do. **Keep Both**
  is the default, so pressing Return never throws anything away. **Replace**
  moves the old item to the Trash, so you can still get it back. **Skip**
  leaves that item out. Tick the box to use the same answer for the rest.
- **Undo (⌘Z)** reverses rename, move, copy, move to Trash and new folder,
  including a Replace.
- **Progress** for copies shows at the bottom of the window: how much is
  done, the speed and the time left, with a button to stop. Stopping removes
  the unfinished copy.
- **A file that can't be copied doesn't stop the job.** The rest are copied,
  and at the end a list shows what was skipped and why. **Copy List** puts
  the whole list on the clipboard.
- **Moving to another drive** copies first and removes the original only if
  every file arrived. If some couldn't be copied, the original stays where it
  was.
- **Duplicate (⌘D)** makes a copy next to the original, named "Name - Copy".

### Archives

- **Compress to ZIP File** makes a ZIP of the selected items.
- **Extract All** unpacks ZIP and TAR files (.tar, .tar.gz, .tgz and similar)
  into a new folder next to the archive.

### Servers

**File › Connect to Server… (⌘K)** connects to a shared drive by its address,
such as `smb://server/share`. macOS does the connecting and remembers the
password in your Keychain if you ask it to.

### The Trash

Click **Trash** in the sidebar to see it. Right-click it and choose **Empty
Trash…** to delete its contents for good. This asks first and can't be undone.

## Jumping to a folder or command

Press **⇧⌘P** (or **Go › Jump to Folder or Command…**) and type part of a
folder's name. Folders from anywhere on the Mac appear as you type, the best
match first: a name that's exactly what you typed, then names that start
with it, nearer the top of the disk first. Press **↑** and **↓** to move
and **Return** to go there; **Esc** closes the list.

- **Before you type**, it lists the folders this window visited lately and
  the sidebar's folders.
- **Type a path** that starts with `/` or `~` to go there directly, such as
  `~/Proj`. It lists the folders whose names start with what you typed.
- **Commands are there too:** every command in the menu bar, with its
  shortcut and the menu it's in. Type `larger` to find **Larger Icons**, or
  start with `>` to see only commands (`> sort`). Commands that can't be
  used right now are dimmed. With nothing typed, the list doubles as a
  cheat sheet of every shortcut.

## Renaming many items at once

Select several items and press **F2** (or **Edit › Rename Items…**, or
right-click › **Rename Items…**). A window lists every old name next to its
new one, and updates as you change the rules.

Rules run in order, top to bottom. **Add Rule** adds one; the **−** button
removes it.

| Rule | Does |
|---|---|
| **Replace Text** | Finds text and replaces it. Tick **Pattern** to find with a regular expression, the same kind `regex:` searches use; then **Replace with** can use `$1`, `$2` for its groups. Tick **Match Case** to tell capitals apart |
| **Change Case** | lowercase, UPPERCASE, Title Case or Sentence case |
| **Add Text** | Adds text before or after the name |
| **Add Number** | Adds a counter before or after the name: where it starts, how much it goes up by, and how many digits (`001`) |
| **New Name and Number** | Gives every item the same new name with a counter, such as `Holiday 01`, `Holiday 02` |
| **Add Date** | Adds the date the item was created or last modified, in the format you choose |
| **Remove Characters** | Removes a number of characters from the start or the end |

The extension stays as it is unless you tick **Change extensions too**.

**Nothing is renamed if a name can't be used.** A name in red says why:
it's empty, contains `/` or `:`, is too long, is the same as another new
name, is already used by something else in the folder, or would start with
a dot (which hides the item). Fix the rules and **Rename** becomes
available.

Renaming happens all at once: if one item can't be renamed (it's locked, or
it was moved meanwhile), every name is put back as it was. A rename never
replaces anything, and names can swap (`A` to `B` and `B` to `A`). If the
app quits in the middle, or the Mac loses power, it offers to put the old
names back the next time it opens. **⌘Z** undoes the whole batch in one step; an item you
moved, renamed or deleted since keeps what it has now, and the app says
which.

## Tags

Mac File Explorer shows and changes the same tags as Finder.

- **Colored dots** after a name show its tags (up to three). An empty circle
  is a tag with no color. Point at the name to see every tag. The Details
  pane and Properties list them too.
- **Add or remove tags:** right-click › **Tags**, or **File › Tags**. In
  the right-click menu, a check means every selected item has the tag and a
  dash means some do. Choosing a tag adds it to all of them, or takes it off
  all of them if they all have it. **New Tag…** adds a tag with a name you
  type; **Remove All Tags** clears them. Other tags keep their colors.
  **⌘Z** undoes the change.
- **A symbolic link has tags of its own,** as in Finder: tagging the link
  leaves the file it points to alone.
- **The sidebar's Tags section** lists every tag in use on the Mac. Click one
  to find everything with that tag.
- **Search by tag** with `tag:`: `tag:red`, `tag:"Project X"`, `tag:work
  report` (tagged Work and named report), `tag:red;orange` (either),
  `-tag:done` (not tagged Done). `*` and `?` work in tag names:
  `tag:proj*`. A name in quotes is taken exactly as it is, even with a comma
  or `*` in it: `tag:"Q1, 2024"`. Write a quote mark inside it as `\"`:
  `tag:"Say \"hi\""`. Clicking a tag in the sidebar does this for you.

The index keeps file names, not tags, so `tag:` asks Spotlight which files
have the tag. Files Spotlight doesn't index, such as on drives where
Spotlight is off or in folders added to Spotlight's Privacy list, aren't
found by tag. If Spotlight can't answer within 10 seconds, or lists more
than 50,000 tagged items, a note under the search box says the results may
be incomplete.

## Files in iCloud Drive and OneDrive

Files that are only in the cloud, not downloaded to this Mac, have a cloud
mark after their name. Opening one downloads it first, as in Finder.

- **Download Now** (right-click) downloads the selected files without
  opening them; for a folder, every file in it that's only in the cloud.
- **Remove Download** (right-click) frees the space a downloaded cloud file
  takes; for a folder, every file in it. The file stays in the cloud, and
  its name stays in the folder. It's refused for anything with changes that
  haven't finished uploading, so nothing that exists only on this Mac is
  lost.
- **Previews don't download by surprise.** Quick Look (Space) asks before it
  downloads a cloud-only file; moving onto another one while Quick Look is
  open shows its name instead. The Preview pane and icons show a
  placeholder rather than downloading. Copying, duplicating or moving to
  another drive asks first when it would download files.
- **Properties** counts a folder that's only in the cloud without opening
  it, so its size shows as "at least" (≥).

This works for iCloud Drive and for apps that keep files in the cloud the
same way: OneDrive, Dropbox, Google Drive, Box and others.

## Views and panes

| View | Shortcut |
|---|---|
| Extra Large Icons | ⌘1 |
| Large Icons | ⌘2 |
| Medium Icons | ⌘3 |
| Small Icons | ⌘4 |
| List | ⌘5 |
| Details (columns with date, type and size) | ⌘6 |
| Tiles | ⌘7 |
| Content | ⌘8 |
| Columns | ⌘9 |

- **Columns** shows the folders above this one side by side, from your
  home folder (or the top of the drive), as in Finder. Click a folder in any
  column to go there. **←** goes up a column and **→** goes into the
  selected folder. Every column follows Sort, and hidden and cut items are
  dimmed. A search shows its results as a list, then columns come back when
  you clear it.
- **⌘=** and **⌘-** make icons bigger or smaller.
- **Preview pane (⌥P)** shows the selected file on the right.
- **Details pane (⌥⇧P)** shows its size, dates and location.
- **Sort** in the toolbar changes the sort order. In a folder it can also
  group items by name, type, date modified or size.
- **View** in the toolbar switches views, turns the panes on and off, and
  shows or hides file name extensions and hidden items (⇧⌘.).

## Keyboard shortcuts

| Windows and tabs | |
|---|---|
| ⌘N | New window |
| ⌘T | New tab |
| ⌘W | Close tab |
| ⌃Tab | Next tab |

| Going places | |
|---|---|
| ⌘[ / ⌘] | Back / forward (or the mouse's back and forward buttons) |
| ⌘↑ | Up to the parent folder |
| ⌘L or ⇧⌘G | Type a path in the address bar |
| ⇧⌘C | This Mac |
| ⇧⌘H | Home |
| ⇧⌘D | Desktop |
| ⇧⌘O | Documents |
| ⌥⌘L | Downloads |
| ⇧⌘A | Applications |
| ⇧⌘P | Jump to a folder or command |

| Search | |
|---|---|
| ⌘F or ⌘E | Search |
| ⌃⌥Space | Search from any app |
| Esc | Clear the search |
| ⌥⌘R | Open file location |

| Files | |
|---|---|
| Return | Open |
| Space | Quick Look |
| F2 or ⇧⌘Return | Rename (several selected: rename them all with rules) |
| Tab / ⇧Tab | While renaming: rename the next or previous item |
| ⌘D | Duplicate |
| ⇧⌘N | New folder |
| ⌘C / ⌘X / ⌘V | Copy / cut / paste |
| ⌥⌘C | Copy as path |
| Delete or ⌘⌫ | Move to Trash |
| ⇧Delete or ⇧⌘⌫ | Delete permanently |
| ⌘I | Properties |
| ⌘Z | Undo |
| ⌘A / ⌥⌘A | Select all / select none |
| ⇧⌘I | Invert selection |
| ⌘K | Connect to server |

| View | |
|---|---|
| ⌘1 … ⌘9 | Extra Large Icons … Columns |
| ← / → | In Columns: back a column, or into the selected folder |
| ⌘= / ⌘- | Bigger / smaller icons |
| ⌥P | Preview pane |
| ⌥⇧P | Details pane |
| ⇧⌘. | Show hidden items |
| ⌘R or F5 | Refresh |

Settings › Shortcuts has the same list inside the app.

## Settings

Open **Mac File Explorer › Settings… (⌘,)**.

- **General:** the language, the folder new windows open to, the default
  view, file name extensions, hidden items, keeping folders on top when
  sorting by name, and the shortcut that searches from any app.
- **Search & Index:** index status, Full Disk Access, external drives, the
  default search options for new windows, and folders to leave out of the
  index.
- **Shortcuts:** every keyboard shortcut.

## Privacy

- The app keeps a list of file names, folders, sizes and dates. It never
  reads or stores what's inside your files.
- The list stays on your Mac. It's saved encrypted, and only your user
  account can open it.
- The app makes no internet connections. **Check for Updates…** only opens
  the Releases page in your browser, after asking.

[SECURITY.md](SECURITY.md) has the details, including how to remove everything
the app has stored.

## Common questions

**macOS says it can't check the app.** This version isn't signed with an
Apple Developer ID. The [README](../README.md#install) shows how to open it
anyway. Only do that for a copy you got from someone you trust.

**How do I update?** Choose **Mac File Explorer › Check for Updates…**. It
shows your version and opens the Releases page, where you can download the
newest installer. Drag the app onto Applications again and choose
**Replace**.

**After an update, macOS asks about my folders again.** Each new version
counts as a new app to macOS, so it asks again, and Full Disk Access has to
be turned on again. The app also rebuilds its list of file names once.

**How often does it index my Mac?** Once. After that it follows changes as
they happen, including ones made while it was closed. It starts over only
after an update, when you change Full Disk Access or which folders and
drives are searched, when macOS lost track of changes, or when you ask it to
in Settings › Search & Index. Search keeps working meanwhile.

**How do I find a file by what's in it?** Choose **File contents
(Spotlight)** in the search menu.

**Why is a folder's size blank, "—" or "≥"?** Blank means the index doesn't
cover that folder (a network drive, or a folder left out of the index); press
**⌘I** to count it. "—" and "≥" mean macOS kept some or all of the folder
private; allow Full Disk Access to see its full size.

**Does it replace Finder?** No. Finder keeps running, and open and save
dialogs in other apps are unchanged. Right-click any item and choose **Show
in Finder** to switch.
