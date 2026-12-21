# Publishing a release

Releases go on GitHub's Releases page. GitHub hosts the installer for free,
and the README's download link always points at the newest one:

```
https://github.com/llamamellama/mac-file-explorer/releases/latest/download/Mac-File-Explorer.dmg
```

That link only works if every release has a file named exactly
`Mac-File-Explorer.dmg`. `scripts/make-dmg.sh` makes it with that name.

## Steps

1. **Set the version.** Change `VERSION` near the top of
   `scripts/build-app.sh`, for example to `1.1`. People see it in About and
   in Check for Updates.

2. **Run the tests.**

   ```bash
   scripts/test.sh
   ```

3. **Build the installer.** This builds the app too, then writes
   `dist/Mac-File-Explorer.dmg` and `dist/Mac-File-Explorer.dmg.sha256`.

   ```bash
   scripts/make-dmg.sh
   ```

   With an Apple Developer ID, sign and notarize it so it opens without a
   warning (see the README's "Building" section):

   ```bash
   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=notary scripts/make-dmg.sh
   ```

4. **Try the installer.** Open the `.dmg`, drag the app to Applications,
   open it and run a search.

5. **Commit, tag and push.** The tag is the version with a `v` in front.

   ```bash
   git commit -am "Release 1.1"
   ```

   ```bash
   git tag v1.1
   ```

   ```bash
   git push origin main v1.1
   ```

6. **Publish on GitHub.** On the repo page, open **Releases**, then **Draft a
   new release**.
   - **Tag:** choose the tag you pushed.
   - **Title:** "Mac File Explorer 1.1".
   - **Notes:** copy the template below and fill it in. Paste the checksum
     from `dist/Mac-File-Explorer.dmg.sha256`.
   - **Files:** drag in `dist/Mac-File-Explorer.dmg` and
     `dist/Mac-File-Explorer.dmg.sha256`.
   - Leave **Set as the latest release** ticked, then click **Publish
     release**.

7. **Check the link.** Open the README's download link in a private browser
   window. It should download the new installer.

## Release notes template

```markdown
**[Download Mac File Explorer](https://github.com/llamamellama/mac-file-explorer/releases/latest/download/Mac-File-Explorer.dmg)**
for a Mac with Apple silicon and macOS 14 or newer.

### What's new
- …

### Installing
Open the `.dmg` and drag Mac File Explorer onto Applications.
This version isn't signed with an Apple Developer ID, so the first time
you open it macOS says it can't check the app. On macOS 15 or later, click
Done, then open System Settings › Privacy & Security and click Open Anyway.
On macOS 14, Control-click the app and choose Open.
The [user guide](https://github.com/llamamellama/mac-file-explorer/blob/main/docs/USER-GUIDE.md)
explains searching and everyday use.

### Checksum
SHA-256 of `Mac-File-Explorer.dmg`:
`…`
```

## Notes

- **No personal details in commits.** This repo's git settings use
  `llamamellama` and GitHub's private address. Check with
  `git config user.email` before committing from a new clone.
- **Updates are manual.** The app never checks for updates. Check for
  Updates opens the Releases page in the browser, so release notes should
  say what changed.
- **Each ad hoc build is a new app to macOS.** People must approve it again
  and give Full Disk Access again after updating. A Developer ID build
  keeps those across updates.
