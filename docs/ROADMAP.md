# Roadmap

What's planned next, from the review of Find Any File, ForkLift, Commander
One and Path Finder (`reports/` in a local checkout) and from people's
requests. Each release adds its text in every language the app speaks.

## 1.3 (done)

1. **Batch rename.** Rename many items at once with a chain of rules: find
   and replace (optionally with a pattern), change case, add text, number,
   add a date, remove characters. A live preview shows every new name and
   stops on clashes; undo puts every name back in one step.
2. **iCloud and OneDrive status.** Badges for files that are only in the
   cloud, Download Now and Remove Download, and a question before a preview
   downloads a file.
3. **Column view.** Finder-style columns.
4. **Jump-to-folder finder.** Type part of a folder or command name and
   press Return. It lists every command with its shortcut.
5. **Finder tags.** Show and edit tags, a `tag:` search word, and tags in
   the sidebar.

Pending: final testing of cloud downloads.

## 1.4 (planned)

1. **Two folders side by side**, with F5 to copy and F6 to move to the other
   side, and Tab to switch sides. One pane stays the default.
2. **The biggest folders**, as a chart and a list, from the index.
3. **Archives as folders:** browse a ZIP (and other archives) without
   unpacking it, and unpack 7z, RAR and ISO.
4. **Checksums and a duplicate finder.** Duplicates are found by size from
   the index, then by content; removing them moves them to the Trash.
5. **Folder compare and sync**, always with a preview first. Anything sync
   removes goes to the Trash.
6. **Saved window layouts** and a **Drop Stack** shelf for collecting files
   from many folders.
7. **Custom keyboard shortcuts**, and a searchable list of them.
8. **Links that start a search** (`macfileexplorer://search?q=…`), for
   Alfred, Raycast and Shortcuts' Open URL action. They can search and show
   a file, never open or run one.
9. **Saved and recent servers** in Connect to Server.
10. **Small extras:** a read-only text and hex viewer, exporting results as
    TSV or JSON, more columns (tags, date added, last opened), opening other
    terminals (iTerm, Warp, Ghostty), New Folder with Selection, and Replace
    Older and Merge in the name-clash dialog.

## Left out for now

These were debated and left out. They may come back if people ask.

- **App leftovers when an app is trashed** (listing its files in Library).
- **Your own commands on selected files.**
- **Indexing network drives.** Servers don't report changes, so it means
  rescanning other people's shared drives.
- **Replacing Finder for folders** in other apps. It's a Mac-wide setting
  that outlives the app, and Apple doesn't support it.

## Not possible as planned

- **Shortcuts actions** need Apple's full Xcode build tools, which this
  project doesn't use. The search links in 1.4 work from Shortcuts' Open
  URL action instead.
