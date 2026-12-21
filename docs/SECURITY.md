# Security and privacy

Mac File Explorer can see every file name on the Mac, so the list of names
it keeps is sensitive. This page says how it is protected. The audit behind
it is in [SECURITY-AUDIT.md](SECURITY-AUDIT.md).

## What the app keeps

- **A search index:** the name, folder, size, modified date and type of each
  file and folder. It never stores what's inside your files.
- **Settings:** in the app's preferences file
  (`~/Library/Preferences/local.mac-file-explorer.plist`). It holds pinned
  folders, excluded folders and view choices, in plain text.
- **One Keychain item:** the key that encrypts the index.

Nothing else is written by the app. macOS itself may keep Quick Look
thumbnails of files you preview.

## The index is encrypted

- **Where:** `~/Library/Application Support/MacFileExplorer/index-v3.bin`.
- **How:** AES-256-GCM (Apple CryptoKit), in 8 MB chunks.
  - Each saved file gets a random ID.
  - Every chunk is authenticated together with the file's whole header and its own number.
  - So a file that was changed, cut short, reordered, or patched with chunks from another save fails to open, and the app rebuilds it.
- **Checked before use:** the app checks every size in the header, and every offset, parent and child range inside the index, before using them. A damaged or crafted file is rejected; it can't crash the app or make it read past its buffers.
- **Never in plain text:** the index is only ever saved encrypted, and only an encrypted file is loaded. With no usable key, the index stays in memory and nothing is written.
- **Deleted files are forgotten:** when a file is deleted, its name is cleared from the index, so it doesn't stay in the saved file.

## The key

- **What and where:**
  - a random 256-bit key;
  - stored as a generic password in your login Keychain (service "MacFileExplorer index key", account "index-key");
  - never in a file.
- **The account name is fixed.** No setting another program could change decides which item is used.
- **The item must belong to this app.** The key is used only if the Keychain lets just this app read it. An item any app can read, or one that trusts other apps, may have been planted, so it's replaced.
- **No prompts:** the app turns off Keychain prompts while it reads the key, so macOS never asks for your password. If this build may not read the key (a rebuild changed the app's signature), it deletes that key, makes a new one, and builds a new index. Keys left by earlier builds are removed.
- **A locked keychain** is left alone. The index stays in memory for that session, and the saved file is kept.
- **Limit:** another program running as you could still, in principle, create an item that trusts only this app, using a key it knows. A build signed with a Developer ID can use the data-protection keychain, which ties the item to the developer's team and closes this.

## The index folder is private

- **Permissions:** the folder is mode `0700` and the file is `0600`, so other accounts on the Mac can't open them. Before saving, the app checks that the folder is a real folder (not a link) owned by you.
- **Saving:**
  - each save writes a new, uniquely named file, created private (`O_EXCL`, mode 0600);
  - the file is flushed to disk and renamed over the old one in one step, so there's always a complete old or new index;
  - temporary files left by an interrupted save are removed later.
- **Backups:** the file is marked "excluded from backup" before it's put in place, so Time Machine skips it. Encryption still protects any copy.
- **Writes:** the index is saved only when it changed.

## Network

- **The app's code makes no network connections:** no updater, no analytics, no crash reporter. **Check for Updates…** shows the installed version and, if you agree, opens the GitHub Releases page in your browser. The browser makes that connection, not the app.
- **macOS can reach the network on your behalf:**
  - **Share** sends files where you choose (AirDrop, Mail).
  - **Connect to Server** passes the address you type to macOS. It accepts `smb`, `afp`, `nfs`, `cifs` and `vnc`, not unencrypted `ftp`.
  - **Opening a file** launches its app, so a web link opens your browser.
  - **Previewing a cloud file** that isn't stored on this Mac may download it.

## Code signing

`scripts/build-app.sh` signs the app with the **Hardened Runtime**
(`codesign --options runtime`). It adds no entitlements that weaken it:

- no just-in-time code,
- no unsigned libraries,
- no `DYLD_` environment variables,
- no debugger attachment.

**Before an app reaches `dist/`, the build:**
- strips debug symbols and build paths from the binary;
- checks the signature, the Hardened Runtime and, with a Developer ID, the signer;
- refuses to finish if any check fails.

The app is **not sandboxed**. A file explorer has to browse and search the
whole disk, and the App Sandbox would limit it to folders you pick one by one.

## Giving the app to other people

- **The current build is signed ad hoc.**
  - That suits your own Mac.
  - On another Mac, Gatekeeper can't tell who made it. If the copy was downloaded, it warns on the first open, and the person has to approve it in System Settings.
  - A copy passed on a USB stick or network share isn't checked at all.
- **Checksum:** `scripts/make-dmg.sh` writes the installer's SHA-256 checksum next to it (`.dmg.sha256`). Put it in the release notes, so people can check their copy before they approve it:

  ```bash
  shasum -a 256 ~/Downloads/Mac-File-Explorer.dmg
  ```

- **The real fix is your own Apple Developer ID** (the Apple Developer Program), plus Apple's notarization. `make-dmg.sh` signs, notarizes and checks everything when `SIGN_IDENTITY` and `NOTARY_PROFILE` are set (see the README). That path hasn't been tested yet.
  - The app then opens with no warning.
  - Its identity stays the same across updates, so Full Disk Access and folder approvals carry over.
  - Device management can approve it in advance.

## Files and programs

- **No shell:** file names never go through a shell. `ditto`, `zip` and `tar` run directly, with each name as its own argument, so a name like `-rf` is read as a file.
- **Rename** refuses names with `/`, and `.` or `..`.
- **Copy as Path** quotes any path that isn't plain, so pasting it into Terminal can't run a command hidden in a file name.
- **Look-alike names:**
  - Names are shown as they really are. Characters that reorder text (used to make `Report\u{202E}fdp.app` look like `Reportppa.pdf`) and line breaks show as visible marks.
  - The extension of an app, program or installer is always shown, even with extensions turned off.
  - Symlinked folders have a link badge and say "symbolic link".
- **Opening a program** that macOS won't check asks first, saying what it really is. "Won't check" means it wasn't downloaded and isn't in an Applications folder. Opening more than 15 items at once also asks.
- **Archives:** Extract All always extracts into a new folder, and ditto and tar keep every entry inside it. Downloaded archives pass their quarantine mark to what they contain, so Gatekeeper still checks it. Compress works on items from several folders (search results) by gathering them first, so the archive holds exactly what you picked. Compressing one file doesn't store the name of the folder it was in.
- **Long-running tools:** Stop ends a compress or extract right away, and removes the partial result.
- **Index scanning:** the scanner never follows a symlink anywhere in a folder's path. So swapping a folder for a link can't redirect it, or make macOS ask about a folder you didn't open.

## Permissions macOS asks about

- **Desktop, Documents, Downloads, iCloud Drive and cloud folders (OneDrive, Google Drive, Dropbox):**
  - Without Full Disk Access, macOS asks you once about each.
  - The first scan leaves them out, so an unanswered question can't stall it.
  - After you close the welcome screen, the app scans them one at a time.
  - If you click Don't Allow, those folders just aren't searched.
- **Other apps' data** (`~/Library/Containers`, `~/Library/Group Containers`): without Full Disk Access these are skipped. Reading them would make macOS ask about each app.
- **Full Disk Access (optional):** this lets search see everything, with no questions. Turn it on in System Settings › Privacy & Security › Full Disk Access. The app never asks for it on its own; it only offers a button that opens that page.
- **A new build** signed ad hoc is a new app to macOS. Full Disk Access, the folder answers and Gatekeeper's approval have to be given again. Give them only to a copy whose checksum you've checked.

## Deleting

- **Delete** moves items to the Trash, and you can undo it. It asks first for 20 or more items, or for several search results, since those can be anywhere on the Mac.
- **Delete Permanently** (Shift+Delete) and **Empty Trash** ask first, and Return means Cancel.
- **Replace in the copy and move dialog:**
  - It puts the new item in place before the old one goes to the Trash, so a failed copy never loses the old one.
  - Undo brings the old one back.
  - It refuses to replace the item being moved, or a folder that contains it, even under another spelling of its path.
  - Keep Both is the default.

## Removing everything the app stored

Quit the app first.

```bash
rm -rf ~/Library/Application\ Support/MacFileExplorer
```

```bash
defaults delete local.mac-file-explorer
```

```bash
security delete-generic-password -s "MacFileExplorer index key"
```

```bash
tccutil reset All local.mac-file-explorer
```

Then drag the app from Applications to the Trash. The `security` command
removes one key per run. Run it again until it reports that no item was
found, since older builds may have left more than one.
