#!/usr/bin/env python3
"""Checks that only SafeFile.swift moves, replaces, empties or deletes files.

A file manager must never lose a file by accident, so every such call lives in
one small, tested module (Sources/ExplorerCore/SafeFile.swift). This fails if
any other source calls the system directly. The few exceptions, each of which
can only touch something the app made itself, are listed below with the reason
and the exact number of calls allowed.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCES = os.path.join(ROOT, "Sources")
SAFE = "ExplorerCore/SafeFile.swift"

# What could move, overwrite, empty or delete a file.
CALLS = re.compile(r"""(?x)
    \.(removeItem|trashItem|moveItem|replaceItem|replaceItemAt|copyItem|linkItem|createFile|recycle)\s*\(
  | (?<![\w.])(?<!func\ )(?:Darwin\.)?(unlink|unlinkat|rmdir|rename|renameat|renamex_np|renameatx_np|truncate|ftruncate
        |removefile|removefileat|exchangedata|clonefile|clonefileat|fclonefileat|copyfile|fcopyfile|creat)\(
  | \.(write)\s*\(to(?:File)?:                       # Data and String: replaces the file
  | (writeBookmarkData)\(
  | (O_TRUNC|O_CREAT)\b
  | FileHandle\((forWritingAtPath|forWritingTo|forUpdating|forUpdatingAtPath):
  | fopen\(
  | Darwin\.remove\(
  | (?<![\w.])(?<!func\ )(?<!case\ )remove\([^)\s]
  | OutputStream\(
""")

# file: (calls allowed, why they can't touch a user's file)
ALLOWED = {
    "ExplorerCore/FileCopier.swift": (6, "makes files only in its own private Stage folder, from open folders"),
    "ExplorerCore/IndexStore.swift": (None, "the app's own index file in Application Support"),
    "ExplorerCore/IndexService.swift": (1, "the app's own index file in Application Support"),
    "ExplorerCore/BatchRename.swift": (None, "the app's own rename journal in Application Support"),
    "mfe/main.swift": (None, "the developer tool's own temporary folder; not shipped"),
    "MacFileExplorer/DebugSnapshot.swift": (None, "debug builds only"),
}


def strip(line):
    """The code on a line, without its comment."""
    return re.sub(r"(^|\s)//.*$", "", line)


def main():
    problems, counts = [], {}
    for folder, _, files in os.walk(SOURCES):
        for name in sorted(files):
            if not name.endswith((".swift", ".c")):
                continue
            path = os.path.join(folder, name)
            rel = os.path.relpath(path, SOURCES)
            if rel == SAFE:
                continue
            for i, line in enumerate(open(path, encoding="utf-8"), 1):
                m = CALLS.search(strip(line))
                if not m:
                    continue
                counts[rel] = counts.get(rel, 0) + 1
                if rel not in ALLOWED:
                    problems.append(f"{rel}:{i}: {m.group(0).strip()} - use SafeFile instead")
    for rel, (limit, why) in ALLOWED.items():
        if limit is not None and counts.get(rel, 0) != limit:
            problems.append(f"{rel}: {counts.get(rel, 0)} direct file calls, {limit} expected ({why}). "
                            "Check the change, then update this list.")
    debug = open(os.path.join(SOURCES, "MacFileExplorer/DebugSnapshot.swift"), encoding="utf-8").read().strip()
    if not (debug.startswith("#if DEBUG") and debug.endswith("#endif") and debug.count("\n#endif") == 1):
        problems.append("MacFileExplorer/DebugSnapshot.swift: must be entirely inside #if DEBUG")
    for p in problems:
        print(p)
    print(f"File safety: {len(problems)} problems.")
    return 1 if problems else 0


sys.exit(main())
