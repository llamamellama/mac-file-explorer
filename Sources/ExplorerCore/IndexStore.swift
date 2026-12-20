import CryptoKit
import Foundation

/// Saves and loads a `FileIndex` as one binary file.
public enum IndexStore {
    static let magic = Array("MFEIDX03".utf8)
    static let encryptedMagic = Array("MFEENC01".utf8)

    public enum StoreError: Error { case badFormat, ioError(String) }

    /// Size of one encrypted chunk of plaintext.
    static let chunkSize = 8 << 20

    /// Writes the index to `url`. With a key, the file is encrypted with
    /// AES-GCM in 8 MB chunks; each chunk's position is authenticated so
    /// chunks can't be reordered, dropped or swapped between files.
    /// The folder is made private to the user (0700) and the file 0600.
    public static func save(_ index: FileIndex, to url: URL, key: SymmetricKey?) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).tmp")
        _ = try? FileManager.default.removeItem(at: tmp)
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]),
              let handle = FileHandle(forWritingAtPath: tmp.path) else {
            throw StoreError.ioError("cannot write \(tmp.path)")
        }

        do {
            try index.lock.read {
                let header = makeHeader(index)
                let segments: [UnsafeRawBufferPointer] = [
                    UnsafeRawBufferPointer(start: UnsafeRawPointer(index.entries.base), count: index.entries.byteCount),
                    UnsafeRawBufferPointer(start: UnsafeRawPointer(index.names.base), count: index.names.byteCount),
                    UnsafeRawBufferPointer(start: UnsafeRawPointer(index.folded.base), count: index.folded.byteCount),
                ]
                try header.withUnsafeBytes { headerBytes in
                    let all = [headerBytes] + segments
                    if let key {
                        try writeEncrypted(all, key: key, to: handle)
                    } else {
                        for seg in all where seg.count > 0 {
                            try handle.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: seg.baseAddress!),
                                                              count: seg.count, deallocator: .none))
                        }
                    }
                }
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        var target = url
        _ = try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
        // The index can be rebuilt; keep it out of backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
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

    static func chunkAAD(index: UInt32, count: UInt32, total: UInt64) -> Data {
        var d = Data()
        withUnsafeBytes(of: index) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: count) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: total) { d.append(contentsOf: $0) }
        return d
    }

    static func writeEncrypted(_ segments: [UnsafeRawBufferPointer], key: SymmetricKey, to handle: FileHandle) throws {
        let total = segments.reduce(0) { $0 + $1.count }
        let chunkCount = max(1, (total + chunkSize - 1) / chunkSize)
        var head = Data(encryptedMagic)
        withUnsafeBytes(of: UInt32(chunkCount)) { head.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(total)) { head.append(contentsOf: $0) }
        try handle.write(contentsOf: head)

        var buffer = Data()
        buffer.reserveCapacity(chunkSize)
        var chunkIndex: UInt32 = 0
        func sealAndWrite() throws {
            let aad = chunkAAD(index: chunkIndex, count: UInt32(chunkCount), total: UInt64(total))
            let box = try AES.GCM.seal(buffer, using: key, authenticating: aad)
            guard let combined = box.combined else { throw StoreError.badFormat }
            var lenBytes = Data()
            withUnsafeBytes(of: UInt32(combined.count)) { lenBytes.append(contentsOf: $0) }
            try handle.write(contentsOf: lenBytes)
            try handle.write(contentsOf: combined)
            buffer.removeAll(keepingCapacity: true)
            chunkIndex += 1
        }
        for seg in segments where seg.count > 0 {
            var pos = 0
            while pos < seg.count {
                let n = min(chunkSize - buffer.count, seg.count - pos)
                buffer.append(seg.baseAddress!.assumingMemoryBound(to: UInt8.self) + pos, count: n)
                pos += n
                if buffer.count == chunkSize { try sealAndWrite() }
            }
        }
        if !buffer.isEmpty || chunkIndex == 0 { try sealAndWrite() }
        guard Int(chunkIndex) == chunkCount else { throw StoreError.badFormat }
    }

    static func decrypt(_ data: Data, key: SymmetricKey) throws -> Data {
        var pos = encryptedMagic.count
        func get<T>(_: T.Type) throws -> T {
            guard pos + MemoryLayout<T>.size <= data.count else { throw StoreError.badFormat }
            let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos, as: T.self) }
            pos += MemoryLayout<T>.size
            return v
        }
        let chunkCount = try get(UInt32.self)
        let total = try get(UInt64.self)
        var plain = Data()
        plain.reserveCapacity(Int(total))
        for i in 0..<chunkCount {
            let len = Int(try get(UInt32.self))
            guard pos + len <= data.count else { throw StoreError.badFormat }
            let box = try AES.GCM.SealedBox(combined: data.subdata(in: pos..<(pos + len)))
            pos += len
            plain.append(try AES.GCM.open(box, using: key,
                                          authenticating: chunkAAD(index: i, count: chunkCount, total: total)))
        }
        guard plain.count == Int(total), pos == data.count else { throw StoreError.badFormat }
        return plain
    }

    /// Loads an index saved by `save`. With a key, only an encrypted file
    /// made with that key is accepted.
    public static func load(from url: URL, key: SymmetricKey?) throws -> FileIndex {
        var data = try Data(contentsOf: url, options: .alwaysMapped)
        let isEncrypted = data.count >= encryptedMagic.count && Array(data.prefix(encryptedMagic.count)) == encryptedMagic
        if let key {
            guard isEncrypted else { throw StoreError.badFormat }
            data = try decrypt(data, key: key)
        } else if isEncrypted {
            throw StoreError.badFormat
        }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> FileIndex {
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> FileIndex in
            var pos = 0
            func need(_ n: Int) throws { if pos + n > raw.count { throw StoreError.badFormat } }
            func get<T>(_: T.Type) throws -> T {
                try need(MemoryLayout<T>.size)
                let v = raw.loadUnaligned(fromByteOffset: pos, as: T.self)
                pos += MemoryLayout<T>.size
                return v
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
            guard try get(UInt32.self) == UInt32(MemoryLayout<IndexEntry>.stride) else { throw StoreError.badFormat }
            let entryCount = Int(try get(UInt64.self))
            let namesCount = Int(try get(UInt64.self))
            let foldedCount = Int(try get(UInt64.self))

            let index = FileIndex(entryCapacity: entryCount + 1024, nameCapacity: max(namesCount, foldedCount) + 65536)
            index.lastEventId = try get(UInt64.self)
            index.generation = try get(UInt64.self)
            index.deletedCount = Int(try get(UInt64.self))
            index.builtAt = Date(timeIntervalSince1970: try get(Double.self))
            index.volumeUUID = try getString()
            index.configSignature = try getString()
            let rootCount = Int(try get(UInt32.self))
            for _ in 0..<rootCount { index.roots.append(try get(Int32.self)) }
            let extraCount = Int(try get(UInt32.self))
            for _ in 0..<extraCount {
                let k = try get(Int32.self)
                let n = Int(try get(UInt32.self))
                var v: [Int32] = []
                v.reserveCapacity(n)
                for _ in 0..<n { v.append(try get(Int32.self)) }
                index.extraChildren[k] = v
            }

            let entryBytes = entryCount * MemoryLayout<IndexEntry>.stride
            try need(entryBytes + namesCount + foldedCount)
            index.entries.load(from: UnsafeRawBufferPointer(rebasing: raw[pos..<(pos + entryBytes)]))
            pos += entryBytes
            index.names.load(from: UnsafeRawBufferPointer(rebasing: raw[pos..<(pos + namesCount)]))
            pos += namesCount
            index.folded.load(from: UnsafeRawBufferPointer(rebasing: raw[pos..<(pos + foldedCount)]))
            return index
        }
    }
}
