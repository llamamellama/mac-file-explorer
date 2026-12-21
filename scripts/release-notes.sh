#!/bin/bash
# Prints the notes for a GitHub release, for the release workflow.
#
#   scripts/release-notes.sh v1.2 > notes.md
#
# "What's new" is the tag's message (git tag -a v1.2 -m "…"), or the
# commit's message if the tag has none. Run it after scripts/make-dmg.sh, so
# the checksum is there.
set -euo pipefail
cd "$(dirname "$0")/.."
TAG="${1:?usage: release-notes.sh <tag>}"
REPO="${GITHUB_REPOSITORY:-llamamellama/mac-file-explorer}"
SUM_FILE="dist/Mac-File-Explorer.dmg.sha256"
[[ -f "$SUM_FILE" ]] || { echo "No $SUM_FILE. Run scripts/make-dmg.sh first." >&2; exit 1; }
SUM="$(cut -d' ' -f1 "$SUM_FILE")"

NEWS=""
if [[ "$(git cat-file -t "refs/tags/$TAG" 2>/dev/null)" == "tag" ]]; then
    NEWS="$(git tag -l --format='%(contents)' "$TAG" | sed '/-----BEGIN PGP SIGNATURE-----/,$d')"
fi
if [[ -z "${NEWS//[[:space:]]/}" ]]; then
    # The commit message, without trailers such as Co-Authored-By.
    NEWS="$(git log -1 --format=%B | git interpret-trailers --only-input --unfold | sed '/^[A-Za-z-]*: .*@/d')"
fi

cat <<NOTES
**[Download Mac File Explorer](https://github.com/$REPO/releases/download/$TAG/Mac-File-Explorer.dmg)**
for a Mac with Apple silicon (M1 or later) and macOS 14 Sonoma or newer.

### What's new

$NEWS

### Installing

1. Open \`Mac-File-Explorer.dmg\` and drag Mac File Explorer onto Applications.
2. Open it from Applications. This version isn't signed with an Apple
   Developer ID, so macOS says it can't check the app. On macOS 15 or later,
   click Done, then open System Settings › Privacy & Security and click
   Open Anyway. On macOS 14, Control-click the app and choose Open.
3. In the welcome screen, allow Full Disk Access so search can find every file.

The [user guide](https://github.com/$REPO/blob/main/docs/USER-GUIDE.md)
explains searching and everyday use.

### Checksum

SHA-256 of \`Mac-File-Explorer.dmg\`:
\`$SUM\`
NOTES
