import Foundation
import CFileScan

extension FileIndex {
    /// Re-lists folders that changed and applies the differences.
    /// File-system work happens outside the lock; each folder's changes are
    /// applied under one short write lock. Returns the number of changes.
    /// Folders in `skipping` aren't listed, even when a recursive refresh
    /// reaches them.
    @discardableResult
    public func refresh(directories: [(path: String, recursive: Bool)], configuration: IndexConfiguration,
                 skipping: Set<String> = []) -> Int {
        let rules = ScanRules(configuration)
        struct Job { var dir: Int32?; var path: String; var recursive: Bool; var isNew: Bool }

        let cache = ChildNameCache()
        var jobs = directories.map { Job(dir: nil, path: FileIndex.normalize(path: $0.path), recursive: $0.recursive, isNew: false) }
        var visited = Set<String>()
        var changes = 0
        var listing = cfs_listing()
        cfs_listing_init(&listing)
        cfs_set_thread_skip_dataless(1)
        defer {
            cfs_listing_free(&listing)
            cfs_set_thread_skip_dataless(0)
        }

        while let job = jobs.popLast() {
            if job.dir == nil {
                if visited.contains(job.path) { continue }
                visited.insert(job.path)
            }

            // Find the folder in the index.
            var dirIndex: Int32
            var dirPath = job.path
            if let d = job.dir {
                dirIndex = d
            } else {
                // Exact names only: a look-alike name (another case or width)
                // is a different folder on disk.
                let found = lock.read { lookupUnlocked(path: job.path, exact: true, cache: cache) }
                if let d = found.found {
                    dirIndex = d
                } else if let deepest = found.deepest {
                    // The folder is new or its parent changed: re-list the
                    // deepest folder we know, which adds the missing parts.
                    if !visited.contains(found.deepestPath) {
                        jobs.append(Job(dir: deepest, path: found.deepestPath, recursive: false, isNew: false))
                        visited.insert(found.deepestPath)
                    }
                    continue
                } else {
                    continue  // not under any root
                }
            }

            let (entry, isRoot) = lock.read { (entries[Int(dirIndex)], entries[Int(dirIndex)].parent < 0) }
            guard entry.isDirectory, !entry.has(.deleted) else { continue }
            if !isRoot {
                let name = lock.read { nameUnlocked(Int(dirIndex)) }
                let parentPath = (dirPath as NSString).deletingLastPathComponent
                if !rules.shouldDescend(path: dirPath, name: name, parentPath: parentPath, flags: entry.flags) {
                    continue
                }
            }
            if dirPath.isEmpty { dirPath = lock.read { pathUnlocked(Int(dirIndex)) } }
            if !skipping.isEmpty && skipping.contains(dirPath) { continue }

            let err = dirPath.withCString { cfs_list_dir($0, &listing) }
            if err == ENOENT || err == ENOTDIR {
                if !isRoot {
                    lock.write {
                        markDeletedSubtree(Int(dirIndex))
                        generation += 1
                    }
                    changes += 1
                }
                continue
            }
            if err == EPERM || err == EACCES {
                // macOS refused: its contents (and size) are unknown, not empty.
                lock.write {
                    if entries[Int(dirIndex)].flags & EntryFlags.unreadable.rawValue == 0 {
                        entries[Int(dirIndex)].flags |= EntryFlags.unreadable.rawValue
                        generation += 1
                    }
                }
                continue
            }
            if err != 0 { continue }
            lock.write {
                if entries[Int(dirIndex)].flags & EntryFlags.unreadable.rawValue != 0 {
                    entries[Int(dirIndex)].flags &= ~EntryFlags.unreadable.rawValue
                    generation += 1
                }
            }

            let block = ListedBlock(listing: &listing, parent: dirIndex, parentPath: dirPath,
                                    parentFlags: entry.flags, rules: rules)
            let descendable = Set(block.subdirectories.map { $0.0 })

            var follow: [Job] = []
            lock.write {
                cache.invalidate(dirIndex)
                let existing = childrenUnlocked(Int(dirIndex))
                if existing.isEmpty && extraChildren[dirIndex] == nil && childRange(entries[Int(dirIndex)]).isEmpty {
                    // First listing of this folder: add everything as one block.
                    guard hasRoom(entries: block.entries.count, names: block.names.count, folded: block.folded.count)
                    else { return }
                    let base = block.append(to: self)
                    setChildRange(Int(dirIndex), start: base, count: block.entries.count)
                    for (k, name) in block.subdirectories {
                        follow.append(Job(dir: Int32(base + k), path: ScanRules.childPath(dirPath, name),
                                          recursive: true, isNew: true))
                    }
                    changes += block.entries.count
                    if !block.entries.isEmpty { generation += 1 }
                    return
                }

                var byName: [[UInt8]: Int32] = [:]
                byName.reserveCapacity(existing.count)
                for c in existing { byName[Array(nameBytes(Int(c)))] = c }

                var localChanges = 0
                for (k, var ne) in block.entries.enumerated() {
                    let nb = Array(block.names[Int(ne.nameOff)..<(Int(ne.nameOff) + Int(ne.nameLen))])
                    let childPath = ScanRules.childPath(dirPath, String(decoding: nb, as: UTF8.self))
                    if let old = byName.removeValue(forKey: nb) {
                        var oe = entries[Int(old)]
                        if oe.kind == ne.kind {
                            let keep = oe.flags & (EntryFlags.deleted.rawValue | EntryFlags.unreadable.rawValue)
                            let newFlags = (ne.flags & ~EntryFlags.unreadable.rawValue) | (keep & EntryFlags.unreadable.rawValue)
                            if oe.mtime != ne.mtime || oe.ctime != ne.ctime || oe.flags != newFlags
                                || (!oe.isDirectory && oe.sizeOrChildren != ne.sizeOrChildren) {
                                oe.mtime = ne.mtime
                                oe.ctime = ne.ctime
                                oe.flags = newFlags
                                if !oe.isDirectory { oe.sizeOrChildren = ne.sizeOrChildren }
                                entries[Int(old)] = oe
                                localChanges += 1
                            }
                            if job.recursive && oe.isDirectory && descendable.contains(k) {
                                follow.append(Job(dir: old, path: childPath, recursive: true, isNew: false))
                            }
                            continue
                        }
                        markDeletedSubtree(Int(old))
                        localChanges += 1
                    }
                    // A new entry.
                    guard hasRoom(entries: 1, names: nb.count + 1, folded: Int(ne.foldLen) + 1) else { continue }
                    ne.parent = dirIndex
                    let fold = Array(block.folded[Int(ne.foldOff)..<(Int(ne.foldOff) + Int(ne.foldLen))])
                    let newIndex = nb.withUnsafeBufferPointer { buf in
                        appendEntry(name: buf, folded: fold, parent: dirIndex, kind: ne.kind,
                                    flags: ne.flags, size: ne.sizeOrChildren, mtime: ne.mtime, ctime: ne.ctime)
                    }
                    extraChildren[dirIndex, default: []].append(newIndex)
                    localChanges += 1
                    if ne.isDirectory && descendable.contains(k) {
                        follow.append(Job(dir: newIndex, path: childPath, recursive: true, isNew: true))
                    }
                }
                // Whatever is left was removed from disk.
                for (_, gone) in byName {
                    markDeletedSubtree(Int(gone))
                    localChanges += 1
                }
                // Drop deleted entries from the added-children list, so lookups
                // in folders with heavy churn don't keep scanning them.
                if var extra = extraChildren[dirIndex] {
                    extra.removeAll { entries[Int($0)].has(.deleted) }
                    extraChildren[dirIndex] = extra.isEmpty ? nil : extra
                }
                if localChanges > 0 { generation += 1 }
                changes += localChanges
            }
            jobs.append(contentsOf: follow)
        }
        return changes
    }
}
