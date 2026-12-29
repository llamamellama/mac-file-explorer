import CryptoKit
import Foundation

/// Saves and loads a `FileIndex` as one encrypted file.
///
/// File layout: "MFEENC02", a random 16-byte file ID, the chunk count
/// (UInt32) and the plaintext length (UInt64), then each chunk as a UInt32
/// length and an AES-GCM sealed box (nonce, ciphertext, tag). Every chunk is
/// authenticated together with the whole header and its own number, so
/// chunks can't be dropped, reordered, cut short, or swapped in from another
/// saved file. The plaintext is a header ("MFEIDX04" …) followed by the raw
/// entry, name and folded-name buffers.
public enum IndexStore {
    static let magic = Array("MFEIDX04".utf8)
    static let encryptedMagic = Array("MFEENC02".utf8)
    static let fileIDSize = 16
    /// Bytes AES-GCM adds to each chunk: a 12-byte nonce and a 16-byte tag.
    static let sealOverhead = 28

    public enum StoreError: Error { case badFormat, ioError(String) }

    /// Size of one encrypted chunk of plaintext.
    static let chunkSize = 8 << 20

    // MARK: - Saving

    /// Writes the index to `url`, encrypted with `key`. The folder must be
    /// private to this user (0700). The file is written to a new 0600 file,
    /// flushed to disk, and renamed over the old one in one step, so there
    /// is always either the old index or the new one.
    public static func save(_ index: FileIndex, to url: URL, key: SymmetricKey) throws {
        let dir = url.deletingLastPathComponent()
        try preparePrivateFolder(dir)
        removeStaleTemporaryFiles(for: url)

        // Copy the index under the read lock, which takes milliseconds, then
        // encrypt and write without holding it.
        let plain: Data = index.lock.read {
            var d = makeHeader(index)
            d.reserveCapacity(d.count + index.entries.byteCount + index.names.byteCount + index.folded.byteCount)
            d.append(UnsafeBufferPointer(start: UnsafeRawPointer(index.entries.base).assumingMemoryBound(to: UInt8.self),
                                         count: index.entries.byteCount))
            d.append(UnsafeBufferPointer(start: index.names.base, count: index.names.byteCount))
            d.append(UnsafeBufferPointer(start: index.folded.base, count: index.folded.byteCount))
            return d
        }

        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError.ioError("cannot create \(tmp.lastPathComponent): \(String(cString: strerror(errno)))") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try writeEncrypted(plain, key: key, to: handle)
            guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw StoreError.ioError("cannot flush the index") }
            try handle.close()
            // The index can be rebuilt; keep it out of backups. Set before the
            // rename, so the file is never in place without the mark.
            var t = tmp
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? t.setResourceValues(values)
            guard rename(tmp.path, url.path) == 0 else { throw StoreError.ioError("cannot replace the index") }
        } catch {
            try? handle.close()
            unlink(tmp.path)
            throw error
        }
    }

    /// Creates the folder if needed and makes sure it's a real folder (not a
    /// link), owned by this user, with mode 0700.
    static func preparePrivateFolder(_ dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(dir.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else {
            throw StoreError.ioError("\(dir.path) isn't a folder owned by you")
        }
        if st.st_mode & 0o777 != 0o700 {
            guard chmod(dir.path, 0o700) == 0 else { throw StoreError.ioError("cannot make \(dir.path) private") }
        }
    }

    /// Removes temporary files left by a save that was interrupted (older
    /// than ten minutes, so a save running in another copy of the app is safe).
    static func removeStaleTemporaryFiles(for url: URL) {
        let dir = url.deletingLastPathComponent()
        let prefix = ".\(url.lastPathComponent)."
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".tmp") {
            let path = dir.appendingPathComponent(name).path
            var st = stat()
            if lstat(path, &st) == 0, Date().timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) > 600 {
                unlink(path)
            }
        }
    }

    static func makeHeader(_ index: FileIndex) -> Data {
        var header = Data()
        header.append(contentsOf: magic)
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { header.append(contentsOf: $0) } }
        func putString(_ s: String) { let b = Array(s.utf8); put(UInt32(b.count)); header.append(contentsOf: b) }

        put(UInt32(MemoryLayout<IndexEntry>.stride))
        put(UInt64(index.entries.count))
        put(UInt64(index.names.count))
        put(UInt64(index.folded.count))
        put(index.lastEventId)
        put(index.generation)
        put(UInt64(index.deletedCount))
        put(index.builtAt.timeIntervalSince1970)
        putString(index.volumeUUID)
        putString(index.configSignature)
        put(UInt32(index.roots.count))
        for r in index.roots { put(r) }
        put(UInt32(index.extraChildren.count))
        for (k, v) in index.extraChildren {
            put(k)
            put(UInt32(v.count))
            for c in v { put(c) }
        }
        return header
    }

    // MARK: - Encryption

    static func fileHeader(fileID: Data, chunkCount: UInt32, total: UInt64) -> Data {
        var head = Data(encryptedMagic)
        head.append(fileID)
        withUnsafeBytes(of: chunkCount) { head.append(contentsOf: $0) }
        withUnsafeBytes(of: total) { head.append(contentsOf: $0) }
        return head
    }

    /// Each chunk is authenticated with the whole file header and its number.
    static func chunkAAD(header: Data, index: UInt32) -> Data {
        var d = header
        withUnsafeBytes(of: index) { d.append(contentsOf: $0) }
        return d
    }

    static func writeEncrypted(_ plain: Data, key: SymmetricKey, to handle: FileHandle) throws {
        let total = plain.count
        let chunkCount = max(1, (total + chunkSize - 1) / chunkSize)
        let header = fileHeader(fileID: Data(SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }),
                                chunkCount: UInt32(chunkCount), total: UInt64(total))
        try handle.write(contentsOf: header)
        for i in 0..<chunkCount {
            let lo = i * chunkSize, hi = min(total, lo + chunkSize)
            let box = try AES.GCM.seal(plain[lo..<hi], using: key, authenticating: chunkAAD(header: header, index: UInt32(i)))
            guard let combined = box.combined else { throw StoreError.badFormat }
            var len = Data()
            withUnsafeBytes(of: UInt32(combined.count)) { len.append(contentsOf: $0) }
            try handle.write(contentsOf: len)
            try handle.write(contentsOf: combined)
        }
    }

    /// Checks the header's numbers against the file before using any of them,
    /// then decrypts. A damaged or crafted file throws; it never crashes.
    static func decrypt(_ data: Data, key: SymmetricKey) throws -> Data {
        let headerSize = encryptedMagic.count + fileIDSize + 4 + 8
        guard data.count >= headerSize, Array(data.prefix(encryptedMagic.count)) == encryptedMagic else {
            throw StoreError.badFormat
        }
        let header = data.subdata(in: 0..<headerSize)
        let chunkCount = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: encryptedMagic.count + fileIDSize, as: UInt32.self) }
        let total64 = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: encryptedMagic.count + fileIDSize + 4, as: UInt64.self) }
        guard let total = Int(exactly: total64), total > 0, total <= data.count,
              Int(chunkCount) == (total + chunkSize - 1) / chunkSize else {
            throw StoreError.badFormat
        }
        var plain = Data()
        plain.reserveCapacity(total)
        var pos = headerSize
        for i in 0..<chunkCount {
            let expected = min(chunkSize, total - plain.count) + sealOverhead
            guard pos + 4 <= data.count else { throw StoreError.badFormat }
            let len = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos, as: UInt32.self) })
            pos += 4
            guard len == expected, pos + len <= data.count else { throw StoreError.badFormat }
            let box = try AES.GCM.SealedBox(combined: data.subdata(in: pos..<(pos + len)))
            pos += len
            plain.append(try AES.GCM.open(box, using: key, authenticating: chunkAAD(header: header, index: i)))
        }
        guard plain.count == total, pos == data.count else { throw StoreError.badFormat }
        return plain
    }

    // MARK: - Loading

    /// Loads an index saved by `save` with the same key. Anything else,
    /// including an older or unencrypted format, throws.
    public static func load(from url: URL, key: SymmetricKey) throws -> FileIndex {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        return try parse(try decrypt(data, key: key))
    }

    /// Reads the decrypted index and checks that every count, offset and link
    /// in it is consistent, so even a file made with the right key can't
    /// make the app read or write out of bounds or loop.
    static func parse(_ data: Data) throws -> FileIndex {
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> FileIndex in
            var pos = 0
            func need(_ n: Int) throws { if n < 0 || n > raw.count - pos { throw StoreError.badFormat } }
            func get<T>(_: T.Type) throws -> T {
                try need(MemoryLayout<T>.size)
                let v = raw.loadUnaligned(fromByteOffset: pos, as: T.self)
                pos += MemoryLayout<T>.size
                return v
            }
            func getCount(_ v: UInt64) throws -> Int {
                guard let n = Int(exactly: v), n <= raw.count else { throw StoreError.badFormat }
                return n
            }
            func getString() throws -> String {
                let n = Int(try get(UInt32.self))
                try need(n)
                let s = String(decoding: UnsafeRawBufferPointer(rebasing: raw[pos..<(pos + n)]), as: UTF8.self)
                pos += n
                return s
            }

            try need(magic.count)
            guard Array(raw[0..<magic.count]) == magic else { throw StoreError.badFormat }
            pos = magic.count
            let stride = MemoryLayout<IndexEntry>.stride
            guard try get(UInt32.self) == UInt32(stride) else { throw StoreError.badFormat }
            let entryCount = try getCount(try get(UInt64.self))
            let namesCount = try getCount(try get(UInt64.self))
            let foldedCount = try getCount(try get(UInt64.self))
            guard entryCount <= raw.count / stride else { throw StoreError.badFormat }
            let lastEventId = try get(UInt64.self)
            let generation = try get(UInt64.self)
            let deletedCount = try getCount(try get(UInt64.self))
            let builtAt = try get(Double.self)
            let volumeUUID = try getString()
            let signature = try getString()
            let rootCount = Int(try get(UInt32.self))
            try need(rootCount * 4)
            var roots: [Int32] = []
            for _ in 0..<rootCount { roots.append(try get(Int32.self)) }
            let extraCount = Int(try get(UInt32.self))
            try need(extraCount * 8)
            var extras: [Int32: [Int32]] = [:]
            for _ in 0..<extraCount {
                let k = try get(Int32.self)
                let n = Int(try get(UInt32.self))
                try need(n * 4)
                var v: [Int32] = []
                v.reserveCapacity(n)
                for _ in 0..<n { v.append(try get(Int32.self)) }
                extras[k] = v
            }
            let entryBytes = entryCount * stride
            try need(entryBytes)
            try need(entryBytes + namesCount)
            try need(entryBytes + namesCount + foldedCount)
            guard deletedCount <= entryCount, builtAt.isFinite else { throw StoreError.badFormat }

            // Check every entry before building the index.
            let entries = UnsafeRawBufferPointer(rebasing: raw[pos..<(pos + entryBytes)])
            var prevNameEnd = 0, prevFoldEnd = 0
            for i in 0..<entryCount {
                let e = entries.loadUnaligned(fromByteOffset: i * stride, as: IndexEntry.self)
                let nameStart = Int(e.nameOff), foldStart = Int(e.foldOff)
                guard EntryKind(rawValue: e.kind) != nil,
                      nameStart >= prevNameEnd, nameStart + Int(e.nameLen) < namesCount,
                      foldStart >= prevFoldEnd, foldStart + Int(e.foldLen) < foldedCount else { throw StoreError.badFormat }
                // Each name is followed by a 0, which the pattern matcher
                // relies on to stop.
                guard raw[pos + entryBytes + nameStart + Int(e.nameLen)] == 0,
                      raw[pos + entryBytes + namesCount + foldStart + Int(e.foldLen)] == 0 else { throw StoreError.badFormat }
                prevNameEnd = nameStart + Int(e.nameLen) + 1
                prevFoldEnd = foldStart + Int(e.foldLen) + 1
                // A parent always comes before its children, so there are no cycles.
                if e.parent >= 0 {
                    guard Int(e.parent) < i,
                          entries.loadUnaligned(fromByteOffset: Int(e.parent) * stride, as: IndexEntry.self).isDirectory
                    else { throw StoreError.badFormat }
                } else {
                    guard e.parent == -1, roots.contains(Int32(i)) else { throw StoreError.badFormat }
                }
                if e.isDirectory {
                    let start = Int(e.sizeOrChildren & 0xFFFF_FFFF), count = Int(e.sizeOrChildren >> 32)
                    guard count == 0 || (start > i && start + count <= entryCount) else { throw StoreError.badFormat }
                }
            }
            for r in roots {
                guard r >= 0, Int(r) < entryCount else { throw StoreError.badFormat }
            }
            for (k, v) in extras {
                guard k >= 0, Int(k) < entryCount,
                      entries.loadUnaligned(fromByteOffset: Int(k) * stride, as: IndexEntry.self).isDirectory,
                      v.allSatisfy({ $0 > k && Int($0) < entryCount })
                else { throw StoreError.badFormat }
            }

            let index = FileIndex(entryCapacity: entryCount + 1024, nameCapacity: max(namesCount, foldedCount) + 65536)
            index.lastEventId = lastEventId
            index.generation = generation
            index.deletedCount = deletedCount
            index.builtAt = Date(timeIntervalSince1970: builtAt)
            index.volumeUUID = volumeUUID
            index.configSignature = signature
            index.roots = roots
            index.extraChildren = extras
            index.entries.load(from: entries)
            pos += entryBytes
            index.names.load(from: UnsafeRawBufferPointer(rebasing: raw[pos..<(pos + namesCount)]))
            pos += namesCount
            index.folded.load(from: UnsafeRawBufferPointer(rebasing: raw[pos..<(pos + foldedCount)]))
            return index
        }
    }
}
