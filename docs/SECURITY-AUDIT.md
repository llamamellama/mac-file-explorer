# Security audit — 20 December 2026

**Scope:** the whole app (commit `5650725`), its build scripts, and the
shipped app and installer in `dist/`.

**Method:** four independent reviews, one per area, each given the code and
a threat model but not the authors' conclusions:

1. stored data and encryption;
2. file operations and untrusted input;
3. native code, memory safety and concurrency;
4. build, signing and distribution.

Reviewers built crafted archives, folders and files in a scratch folder to
test claims. They didn't change the project, the real index or the
Keychain. Each finding below was then checked against the code. Ones marked
**confirmed** were also run.

## Summary

- **No Critical issues.** There's no command injection, and no archive
  path traversal (both tested). Quarantine is kept, so Gatekeeper still
  checks downloaded files. Nothing a file name or folder can do corrupts
  memory: overflow checks stay on in the release build, and every raw-pointer
  access to the index happens under its lock.
- **The biggest risk is distribution.** Coworkers would get an app with no
  Developer ID, in an unsigned disk image. The README tells them to override
  Gatekeeper and then grant Full Disk Access. A tampered copy looks exactly
  the same.
- **Confirmed crash:** typing a date range such as `dm:2024..2` crashes the
  app.
- **Possible data loss:** Replace in the copy/move conflict dialog can send
  the item being moved to the Trash, and Compress on search results can
  archive the wrong files.
- **The `mfe` tool decrypts the index for any program you run.**

## Findings

Severity: **High** = likely to cause real harm in the planned use.
**Medium** = harm needs an ordinary mistake or a local attacker. **Low** = needs
unusual conditions, or the harm is small. **Info** = no direct harm.

### High

**H1. Recipients can't tell a real copy from a tampered one, and are told to bypass Gatekeeper.**
- **Where:**
  - `dist/Mac-File-Explorer-1.0.dmg`
  - `README.md` (Install)
  - `scripts/build-app.sh` (signing)
- **What's wrong:**
  - The app is signed ad hoc, and its only identity is its code hash.
  - The disk image is unsigned.
  - `spctl` rejects both.
  - No checksum is published.
  - A copy passed by USB stick or a network share has no quarantine flag, so it shows no warning at all.
- **Scenario:** someone swaps the app in a shared folder. A coworker clicks Open Anyway, as told, then turns on Full Disk Access. The payload can then read Mail, Messages and every file.
- **Also:** every update resets Full Disk Access and the folder approvals. People get used to granting them again.
- **Fix:**
  - Sign with your own Apple Developer ID (the Apple Developer Program), notarize, and staple. `make-dmg.sh` already supports this, untested. This is a personal project, so it's a personal ID, not a company one.
  - Until then, send the image's SHA-256 through a separate channel, and tell people to override Gatekeeper only for a copy that matches.

### Medium

**M1. Typing a date range or a huge number crashes the app.** Confirmed.
- **Where:**
  - `SearchQuery.swift:292`: the range is built without checking that start ≤ end.
  - `:307` and `:259`: huge numbers are converted without a check.
- **Trigger:** `dm:2024..2` (what the box holds while you type `dm:2024..2025`), `dm:2025..2024`, `size:99999999999999999999`.
- **Fix:** swap or reject reversed ranges, and use checked conversions.

**M2. Replace can send the item being moved, or its folder, to the Trash.**
- **Where:** `FileOperations.swift:41-66`.
- **What's wrong:** the conflict check compares path strings. It never asks whether the "existing" item is the source or one of the source's folders. The existing item goes to the Trash before the move has worked. Replace is also the default button.
- **Scenario:** extract a zip, which gives `Downloads/Project/Project`, then move the inner folder up. Replace trashes the outer folder, with the source inside it, and the move then fails. The same happens when one folder is reached under two spellings (`~/Documents` vs `~/documents`, or through a symlink).
- **Fix:**
  - Compare by file identity, and refuse when the target is the source or contains it.
  - Copy to a temporary name first, then swap the items.
  - Add undo, and make Keep Both the default.

**M3. Compress on items from different folders archives the wrong files.**
- **Where:** `FileOperations.swift:376-380`.
- **What's wrong:** zip runs in the first item's folder, with only the names. Items from other folders are skipped, or replaced by a same-named file. zip still reports success.
- **Fix:** use full paths, or allow only one folder, and check what was archived.

**M4. `mfe` decrypts its index for any program you run.**
- **Where:** `Sources/mfe/main.swift`.
- **What's wrong:** the Keychain trusts the program that calls it, so any process running as you can run the bundled `mfe` and list every indexed path. Its saved index never refreshes, so it also keeps the names of deleted files.
- **This Mac:** development runs left `index-cli-v3.bin` (182 MB) there.
- **Fix:** don't save a CLI index by default, or don't ship `mfe` in the app at all.

**M5. Another program may be able to plant the encryption key.** Unconfirmed.
- **Where:**
  - `IndexKeychain.swift`.
  - `AppModel.swift:136`: the account name is read from preferences.
- **What's wrong:** any process running as you can write the app's preferences, or create a Keychain item that any app can read. The app checks neither who made the item nor its access rules. If such an item is accepted, the index, which may include names only Full Disk Access can see, is encrypted with a key the attacker knows.
- **Fix:**
  - Hard-code the account name.
  - Check that the item's access list trusts only this app.
  - Better, use a Developer ID and the data-protection keychain.

**M6. A folder with very many entries can freeze index updates and hang quitting.**
- **Where:**
  - `FileIndex.swift:234-252`: each lookup scans every child.
  - `IndexService.swift:119`: quit waits for the work queue.
- **Trigger:** 100,000 subfolders, each touched, take minutes per batch.
- **Fix:** hash or sort the children, group events by folder, and don't block quit.

**M7. Apps and scripts can look like documents, and opening them has no extra check.**
- **Where:**
  - Name cells (`FileListController.swift:599`).
  - `ExplorerModel.swift:330-356`.
- **What's wrong:**
  - Right-to-left override characters make "Report\u{202E}xslx.app" display as "Reportppa.xlsx".
  - Symlinked folders look like plain folders.
  - Return opens every selected item at once.
  - Files from shares or USB drives have no quarantine, so Gatekeeper doesn't ask.
- **Fix:**
  - Show control characters visibly.
  - Badge symlinked folders.
  - Confirm before opening an app or script that isn't quarantined, or more than about 15 items.

### Low

**Stored data**
- **A 20-byte file crashes the app at every launch.** Confirmed. `IndexStore.swift:147` reserves memory using the file's own size field before checking it. Validate the header first.
- **`parse()` trusts every offset in a saved index.** `IndexStore.swift:174-227`. This needs the key, but `mfe` with no key accepts an unencrypted file. Never load plaintext; check every field.
- **Encrypted chunks aren't tied to one file.** Chunks from two saves of the same length can be swapped, and an old file can be put back. Add a random file ID to the header and to each chunk's authentication.
- **Deleted file names stay in the saved index** until the next full rebuild. Clear their bytes, or compact on save.
- **A locked keychain looks the same as "wrong build".** The app then deletes a good index and leaves orphaned keys. The account name is also saved before the item exists. Check whether the keychain is locked, and save the name only after success.
- **The temp file is briefly mode 0644, and its name is fixed.** There's also no fsync, and old temp files stay after a crash. Create it with `O_EXCL` and mode 0600, fsync, then rename.

**Files and input**
- **Extract or Compress can hang forever, and Stop does nothing.** Output is read only after the tool exits. Read it as it arrives, and stop the tool on Stop.
- **The Delete key (Backspace) trashes items while you're typing to select one.** It also never confirms large trashes. Ignore Delete during type-select, and confirm big or search-result trashes.
- **"Show in Finder" from inside an app bundle launches the app.** `MenuBuilder.swift:104` uses `open`. Use `activateFileViewerSelecting`.
- **The "can't be put inside itself" check is a string test.** A second spelling of a path gets past it, and the copy then runs away (tested: 118 levels deep). Compare file identities.
- **Compressing one file stores its parent folder's name** (`--keepParent`), plus extended attributes. Use `--keepParent` only for folders.
- **Copy as Path doesn't quote paths.** A crafted name pasted into Terminal can run a command. Quote them, as Windows does.
- **Delete Permanently, Replace and Empty Trash default to the destructive button.** Empty Trash also misses other drives, and its comment is wrong. Make Cancel the default.

**Native code and concurrency**
- **Listing by full path follows symlinks in parent folders.** A swap mid-refresh can list another folder, and could trigger a permission prompt. Paths deeper than about 1 KB are never indexed. Walk folders with `openat` and `O_NOFOLLOW`.
- **A full-width twin of a folder name can swap that folder's contents in the index** (`FileIndex.swift:243`). Use exact-byte lookups when refreshing.
- **Waiting writers block new readers.** So a slow search, sort or save can freeze the window. Do the slow work after releasing the lock.
- **`IndexService.configuration` is read on the main thread while the work queue writes it.** Read it under a lock.
- **Very long names can overflow the 4 GiB name buffer.** It takes about 2.8 million crafted files. Use 64-bit offsets, or stop cleanly.
- **Mass renames or deletes force repeated full rebuilds,** and external volumes have no loop guard (unconfirmed). Rate-limit rebuilds, and track the folders already seen.

**Build and installer**
- **Your user name and paths ship inside the installer.** The background bookmark in `.DS_Store` contains them, and so do 51 build paths in the unstripped binary. Strip the binaries, and make the bookmark without a security scope.
- **A failed signing step leaves an unsigned app in `dist/`.** `make-dmg.sh --skip-build` would then package it. Build in a temporary folder, and check the signature before packaging.
- **The untested Developer ID path has gaps.** It doesn't check that the certificate is a Developer ID, fetches no log when notarization fails, and runs no final `spctl` or `stapler validate` check. `mfe` also sits in `Resources`, not `Helpers`.
- **Script safety:**
  - `make-icon.swift` deletes whatever path it's given.
  - In `make-dmg.sh`, the cleanup trap is set after a step that can fail.
  - `python3` comes from PATH.

### Info

- **The index is rewritten every five minutes,** about 180 MB each time, even when nothing changed (`IndexService.swift:229`). That's roughly 50 GB a day of disk writes. Only mark it changed when entries change.
- **The docs need corrections:**
  - "Removing everything" misses the preferences file, which holds pinned and excluded paths.
  - The Gatekeeper steps vary by macOS version, and are needed again for each update.
  - The README doesn't say the app is Apple silicon only.
- **"No network" holds for the app's code.** But Share, Connect to Server (including `ftp`), opening files and Quick Look can reach the network through macOS. Say so, and consider dropping `ftp`.
- **Other small items:**
  - no size check before extracting an archive;
  - Properties on a drive walks every mounted volume;
  - the cache-folder event filter lacks a `/` boundary;
  - very long pasted queries can be slow;
  - `CFBundleVersion` is always 1;
  - the bundle ID (`local.mac-file-explorer`) isn't on a domain you own.

## Confirmed as sound

- **Encryption:** AES-256-GCM with CryptoKit's random nonces and a 256-bit key. Truncation, dropped or reordered chunks, header edits and the plaintext downgrade are all caught.
- **Index files:**
  - the folder is 0700 and the files are 0600;
  - they're marked excluded from backup;
  - nothing is written to disk without a key;
  - logs never contain file names.
- **No shell:** there's one `Process` call, with arguments as an array, and every tool has an absolute path. ditto, tar and zip were tested with names that start with `-`.
- **Archive extraction:** ditto and tar keep entries inside the new folder, refuse to write through symlinks, and never overwrite existing files.
- **Quarantine is kept** by extraction and copying, and opening goes through Launch Services, so Gatekeeper checks downloaded files.
- **Symlinks:** delete, copy, Properties and the attribute toggles act on the link, not its target.
- **Drag, drop and paste** accept file URLs only.
- **Spotlight search text** is passed as a predicate argument, so it can't be injected.
- **Both executables have the Hardened Runtime, with no entitlements.**
  - Library validation is on.
  - Libraries load only from system paths.
  - The debug-only code isn't in the release binary.
- **No networking code and no third-party dependencies.**
- **Inside the index:** the scanner parsing passed an AddressSanitizer run, glob matching is linear, and the path buffers are capped.

## Status after fixes — 20 December 2026

All Medium findings and the code-level Low ones were fixed the same day.
Tests went from 19 to 25, all passing. The app and installer were rebuilt
and re-checked.

| Finding | Status |
|---|---|
| H1 distribution | **Partly fixed:** the installer now comes with a SHA-256 checksum to send separately, and the README tells people to check it before approving the app. It carries no personal paths, and the version shows a real build number. **Still open:** signing with your own Apple Developer ID and notarizing, which needs an Apple Developer Program membership. |
| M1 search crash | **Fixed.** Reversed and half-typed ranges are put in order, huge dates and sizes are clamped, and queries are capped at 2,000 characters. Tested with each crashing input. |
| M2 Replace | **Fixed.** Items are compared by file identity. Replacing the item itself or a folder that holds it is refused. The new item goes into place before the old one goes to the Trash, and Undo restores it. Keep Both is the default. |
| M3 Compress | **Fixed.** Items from several folders are gathered first. Missing items are reported, not skipped. |
| M4 `mfe` | **Fixed.** It's no longer in the app, never saves an index, and never uses the Keychain. This Mac's `index-cli-v3.bin` was deleted. Its old key is removed on the app's next launch. |
| M5 planted key | **Mostly fixed.** The account name is fixed, a key that other apps could read is replaced, and a locked keychain is left alone. Tested: a normal key is accepted and an any-app key is rejected. **Remaining:** an item crafted to trust only this app; closing that needs a Developer ID and the data-protection keychain. |
| M6 big folders | **Fixed.** Lookups in big folders use a name map built once per refresh, deleted entries are pruned, and quitting waits at most 5 s. Tested with 400 subfolders. |
| M7 look-alike files | **Fixed.** Reversing characters and line breaks show as marks. The extensions of programs are always shown. Symlinked folders get a badge and say "symbolic link". Opening a program macOS won't check, or more than 15 items, asks first. |
| Stored-data Low items | **Fixed:** the header is checked before use; every offset, parent and child range is checked; no plaintext load or save; chunks are tied to their file by a random ID; deleted names are cleared; the temp file is unique, created private and flushed before a one-step rename; stale temp files are removed; the folder is checked before saving. |
| File and input Low items | **Fixed:** the tool's output is read while it runs and Stop ends it; Delete right after type-to-select is ignored; large or search-result trashes ask first; Show in Finder reveals rather than opens; the inside-itself check uses identity; single-file Compress has no parent folder name; Copy as Path quotes; destructive dialogs default to Cancel; Empty Trash covers other drives and clears undo; `ftp` is dropped from Connect to Server; Open in Terminal accepts only folders. |
| Native Low items | **Fixed:** listing never follows a symlink in any part of a path (`O_NOFOLLOW_ANY`), with a folder-by-folder fallback past 1 KB paths; updates match names exactly; the save copies the index under the lock and encrypts after; the configuration is read under a lock; a capacity check stops the index instead of overflowing; drift rebuilds run at most every 10 minutes and never cancel a running build; the cache-folder filter has a path boundary. |
| Build Low items | **Fixed:** the binary is stripped and checked for `/Users/` paths; the installer is built in a neutral temp folder and checked for personal paths; the app is assembled and signed in a staging folder, and its signature, Hardened Runtime and signer are checked before it reaches `dist/` or the installer; the Developer ID path checks the certificate type, Apple's verdict, the log, stapling and Gatekeeper; `make-icon.swift` refuses non-`.iconset` paths; the cleanup trap is set right after mounting; no `python3`. |
| Info items | **Fixed:** the five-minute rewrite (it now saves only on change), the doc corrections (preferences file, Gatekeeper steps per macOS version, Apple silicon only, network caveats), Properties stopping at other drives, and `CFBundleVersion`. **Not done:** a size check before extracting, and the bundle ID. macOS also re-adds an empty "provenance" attribute to files when the image is mounted; it holds no personal data. |

## Suggested order (as written before the fixes)

1. **Before anyone else installs it:** fix M1, M2, M3 and M7. Drop `mfe` from the app or stop it saving (M4), and delete this Mac's `index-cli-v3.bin`. Strip personal paths from the installer. Publish a checksum, or better, sign and notarize with your own Developer ID (H1).
2. **Next:** M5 and M6, the stored-data Low items, the Process hang, and the five-minute rewrite.
3. **Then:** the remaining Low and Info items, and the doc corrections.

---

# Audit before 1.3 — December 2026

Independent reviews covered file safety, security and the new features. The
serious problems they found are fixed in 1.3, so please update.
[SECURITY.md](SECURITY.md) describes how the app protects your files, and what
no app can prevent.
