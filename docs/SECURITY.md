# Security and privacy

Mac File Explorer can see every file name on the Mac, so the list of names
it keeps is sensitive. This page says how it is protected.

## What the app keeps

- **A search index:** the name, folder, size, modified date and type of each
  file and folder. It never stores what's inside your files.
- **Settings:** in the app's normal preferences file. These are pinned
  folders, excluded folders and view choices.
- **One Keychain item:** the key that encrypts the index.

Nothing else is written, and nothing leaves the Mac.

## The index is encrypted

- **Where:** `~/Library/Application Support/MacFileExplorer/index-v3.bin`.
- **How:** AES-256-GCM (Apple CryptoKit), in 8 MB chunks. Each chunk is
  sealed with its number, the chunk count and the total length. A file that
  was changed, cut short or reordered fails to open, and the app rebuilds it.
- **Key:** a random 256-bit key, stored as a generic password in your login
  Keychain (service "MacFileExplorer index key"). It never sits in a file.
- **No plain copy on disk:** if the key can't be read or made, the app keeps
  the index in memory only. A file in an old format, or one this build
  can't read, is deleted at launch.
- **No prompts:** the app turns off Keychain prompts while it reads the
  key, so macOS never asks for your password. If macOS refuses (for example,
  after a rebuild changed the app's signature), the app deletes that key if
  macOS allows, or else picks a new name. It then makes a new key, builds a
  new index, and replaces the old file.

## The index folder is private

- The folder is mode `0700` and the file is `0600`, so only your user
  account can open them. Other accounts on the Mac can't.
- Files are written to a temporary file with the same permissions, then
  renamed into place. A crash never leaves a half-written index.
- The file is marked "excluded from backup," so Time Machine and other
  backup tools don't copy the list of file names.

## No network

The app makes no network connections. It has no updater, no analytics and
no crash reporter. "Connect to Server" passes the address you type to macOS.
It only accepts `smb`, `afp`, `nfs`, `ftp`, `cifs` and `vnc` addresses.

## Code signing

`scripts/build-app.sh` signs the app with the **Hardened Runtime**
(`codesign --options runtime`). It adds no entitlements that weaken it:

- no just-in-time code,
- no unsigned libraries,
- no `DYLD_` environment variables,
- no debugger attachment.

The build is signed ad hoc, which suits running it on your own Mac. To give
it to other people, sign it with a Developer ID and have Apple notarize it.
`scripts/make-dmg.sh` does both when `SIGN_IDENTITY` and `NOTARY_PROFILE`
are set (see the README). Until then, Gatekeeper warns on the first open
on other Macs.

The app is **not sandboxed**. A file explorer has to browse and search the
whole disk, and the App Sandbox would limit it to folders you pick one by one.

## File names are never run as commands

- Compress, Extract, Open in Terminal and Copy as Path never pass a file name
  through a shell.
- `ditto`, `zip` and `tar` run through `Process`, with each name as its own
  argument. Names start with `./`, so a name like `-rf` is read as a file,
  not an option.
- Rename refuses names with `/`. It also refuses `.` and `..`.

## Permissions macOS asks about

- **Desktop, Documents, Downloads, iCloud Drive and cloud folders (OneDrive,
  Google Drive, Dropbox):** without Full Disk Access, macOS asks you once
  about each of these. The first scan leaves them out, so an unanswered
  question can't stall it. After you close the welcome screen, the app
  scans them one at a time. If you click Don't Allow, those folders just
  aren't searched.
- **Other apps' data** (`~/Library/Containers`, `~/Library/Group Containers`):
  without Full Disk Access these are skipped. Reading them would make macOS
  ask about each app.
- **Full Disk Access (optional):** this lets search see everything, with no
  questions. Turn it on in System Settings › Privacy & Security › Full Disk
  Access. The app never asks for it on its own. It only offers a button that
  opens that page.
- **Rebuilding the app** with `build-app.sh` gives it a new ad hoc signature.
  macOS then treats it as a new app, so Full Disk Access and the folder
  answers have to be given again.

## Deleting

- Delete moves items to the Trash, and you can undo it.
- Delete Permanently (Shift+Delete) and Empty Trash ask first.
- When you paste or drop an item over one with the same name and choose
  Replace, the old item goes to the Trash. It is not erased.

## Removing everything the app stored

```bash
rm -rf ~/Library/Application\ Support/MacFileExplorer
```

```bash
security delete-generic-password -s "MacFileExplorer index key"
```

Run the second command again until it reports that no item was found. Older
builds may have left more than one key.
