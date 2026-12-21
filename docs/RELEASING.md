# Publishing a release

Releases go on GitHub's Releases page. GitHub hosts the installer for free,
and the README's download link always points at the newest one:

```
https://github.com/llamamellama/mac-file-explorer/releases/latest/download/Mac-File-Explorer.dmg
```

That link only works if every release has a file named exactly
`Mac-File-Explorer.dmg`. `scripts/make-dmg.sh` makes it with that name.

## Steps

A GitHub Actions workflow ([.github/workflows/release.yml](../.github/workflows/release.yml))
does the work. Pushing a version tag starts it. It runs the tests, builds the
installer with the tag's version, checks it, and publishes the release with
the `.dmg`, its checksum and the notes. It takes about 10 minutes.

1. **Commit and push your changes** to `main`.

2. **Tag the version, with what's new as the message.** Each line of the
   message becomes the "What's new" list in the release notes.

   ```bash
   git tag -a v1.1 -m "- Folder sizes in the list
   - Faster search in big folders"
   ```

3. **Push the tag.**

   ```bash
   git push origin v1.1
   ```

4. **Watch it** in the repo's **Actions** tab. When it's green, the release is
   on the Releases page and the README's download link gets it.

5. **Check the link.** Open the README's download link in a private browser
   window. It should download the new installer.

**If it fails:** open the failed run in the Actions tab to see which step
broke. Fix it, then delete the tag and push it again:

```bash
git tag -d v1.1
```

```bash
git push origin :refs/tags/v1.1
```

Tags must look like `v1.2` or `v1.2.3`. The app's version comes from the
tag, so there's nothing to edit before tagging.

### Doing it by hand

Without the workflow, build with `MFE_VERSION=1.1 scripts/make-dmg.sh`, then
make the notes with `scripts/release-notes.sh v1.1 > notes.md`. On GitHub,
open **Releases** › **Draft a new release**, choose the tag, paste the notes,
and attach `dist/Mac-File-Explorer.dmg` and `dist/Mac-File-Explorer.dmg.sha256`.

## Release notes

`scripts/release-notes.sh` writes them: a download link for that version,
the tag's message as "What's new", install steps and the checksum.

## Notes

- **No personal details in commits.** This repo's git settings use
  `llamamellama` and GitHub's private address. Check with
  `git config user.email` before committing from a new clone.
- **Updates are manual.** The app never checks for updates. Check for
  Updates opens the Releases page in the browser, so release notes should
  say what changed.
- **Signing in the workflow** isn't set up. With a Developer ID, store the
  certificate and notarization login as repository secrets, import them into
  a temporary keychain in the workflow, and set `SIGN_IDENTITY` and
  `NOTARY_PROFILE` for `make-dmg.sh`. Then change the install steps in
  `scripts/release-notes.sh`, since the warning goes away.
- **Each ad hoc build is a new app to macOS.** People must approve it again
  and give Full Disk Access again after updating. A Developer ID build
  keeps those across updates.
