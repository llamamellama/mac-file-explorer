// Writes the .DS_Store file that tells Finder how to show the installer
// window: its size, the background picture, icon view, and where each icon
// sits. It needs no Finder scripting, so building the installer shows no
// permission prompts.
//
//   swift scripts/make-dsstore.swift write <volume> <background-file> <width> <height> <icon-size> \
//         <name> <x> <y> [<name> <x> <y> ...]
//   swift scripts/make-dsstore.swift dump <.DS_Store>
//
// <background-file> is a path inside the mounted volume. Icon positions are
// icon centers, in points from the window's top left.
//
// Format: a "buddy allocator" file holding one B-tree ("DSDB") of records,
// each a file name, a four-letter property code, a type and a value.
import Foundation

struct Record {
    let name: String
    let code: String
    let type: String
    let payload: Data  // already encoded for `type`
}

func be32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
func ascii4(_ s: String) -> Data {
    precondition(s.utf8.count == 4, "four-letter code expected: \(s)")
    return Data(s.utf8)
}
func blob(_ d: Data) -> Data { be32(UInt32(d.count)) + d }
func plist(_ dict: [String: Any]) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
}

func encode(_ r: Record) -> Data {
    var d = Data()
    let units = Array(r.name.utf16)
    d += be32(UInt32(units.count))
    for u in units { d += withUnsafeBytes(of: u.bigEndian) { Data($0) } }
    d += ascii4(r.code) + ascii4(r.type) + r.payload
    return d
}

/// Finder keeps records sorted by name (ignoring case), then by code.
func sorted(_ records: [Record]) -> [Record] {
    records.sorted {
        let a = $0.name.lowercased(), b = $1.name.lowercased()
        if a != b { return a < b }
        return Array($0.code.utf8).lexicographicallyPrecedes(Array($1.code.utf8))
    }
}

/// Lays out the blocks in a buddy allocator and returns the file bytes.
func buddyFile(records: [Record]) -> Data {
    var leaf = be32(0) + be32(UInt32(records.count))  // a leaf node: no child pointer
    for r in records { leaf += encode(r) }
    var leafLog = 12
    while (1 << leafLog) < leaf.count { leafLog += 1 }
    let leafOffset = UInt32(1) << UInt32(leafLog)  // 4096 or more, past the root block

    // Blocks: 0 = allocator root at 2048, 1 = DSDB header at 32, 2 = the leaf.
    let addresses: [UInt32] = [2048 | 11, 32 | 5, leafOffset | UInt32(leafLog)]
    let dsdb = be32(2) + be32(0) + be32(UInt32(records.count)) + be32(1) + be32(0x1000)

    // Free lists: start with one free 2^31 block, then carve out what's used.
    var free = [[UInt32]](repeating: [], count: 32)
    free[31] = [0]
    func reserve(_ offset: UInt32, _ log: Int) {
        for level in log...31 {
            let base = offset & ~((UInt32(1) << UInt32(level)) &- 1)
            guard let i = free[level].firstIndex(of: base) else { continue }
            free[level].remove(at: i)
            var block = base, l = level
            while l > log {
                l -= 1
                let half = UInt32(1) << UInt32(l)
                if offset >= block + half { free[l].append(block); block += half } else { free[l].append(block + half) }
            }
            return
        }
        fatalError("block at \(offset) is already used")
    }
    reserve(0, 5)        // the file header
    reserve(32, 5)       // DSDB
    reserve(2048, 11)    // allocator root
    reserve(leafOffset, leafLog)

    var root = be32(UInt32(addresses.count)) + be32(0)
    for i in 0..<256 { root += be32(i < addresses.count ? addresses[i] : 0) }
    root += be32(1) + Data([4]) + Data("DSDB".utf8) + be32(1)
    for list in free {
        root += be32(UInt32(list.count))
        for o in list.sorted() { root += be32(o) }
    }
    precondition(root.count <= 2048 && dsdb.count <= 32)

    let size = 4 + Int(leafOffset) + (1 << leafLog)
    var file = Data(count: size)
    // Offsets inside the file are counted from byte 4.
    func put(_ d: Data, at offset: Int) { file.replaceSubrange((offset + 4)..<(offset + 4 + d.count), with: d) }
    var header = be32(1) + Data("Bud1".utf8) + be32(2048) + be32(UInt32(root.count)) + be32(2048)
    header += Data([0, 0, 0x10, 0x0C, 0, 0, 0, 0x87, 0, 0, 0x20, 0x0B, 0, 0, 0, 0])
    file.replaceSubrange(0..<header.count, with: header)
    put(root, at: 2048)
    put(dsdb, at: 32)
    put(leaf, at: Int(leafOffset))
    return file
}

// MARK: - Reading back, to check a file

struct Reader {
    let d: Data
    init(d: Data) { self.d = Data(d) }  // a copy starts at index 0, unlike a slice
    func u32(_ at: Int) -> UInt32 { d[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
    func block(_ addr: UInt32) -> Int { Int(addr & ~0x1f) + 4 }

    func records() throws -> [(String, String, String, Data)] {
        guard u32(0) == 1, d[4..<8] == Data("Bud1".utf8), u32(8) == u32(16) else { throw Err("not a .DS_Store file") }
        let root = Int(u32(8)) + 4
        let count = Int(u32(root))
        var addrs: [UInt32] = []
        for i in 0..<count { addrs.append(u32(root + 8 + 4 * i)) }
        var p = root + 8 + 4 * ((count + 255) / 256 * 256)
        let tocCount = Int(u32(p)); p += 4
        var dsdb: Int?
        for _ in 0..<tocCount {
            let n = Int(d[p]); p += 1
            let name = String(decoding: d[p..<(p + n)], as: UTF8.self); p += n
            if name == "DSDB" { dsdb = Int(u32(p)) }
            p += 4
        }
        guard let db = dsdb else { throw Err("no DSDB") }
        let h = block(addrs[db])
        guard u32(h + 4) == 0 else { throw Err("only single-node trees are read here") }
        var q = block(addrs[Int(u32(h))])
        guard u32(q) == 0 else { throw Err("not a leaf node") }
        let n = Int(u32(q + 4)); q += 8
        var out: [(String, String, String, Data)] = []
        for _ in 0..<n {
            let len = Int(u32(q)); q += 4
            var units: [UInt16] = []
            for i in 0..<len { units.append(UInt16(d[q + 2 * i]) << 8 | UInt16(d[q + 2 * i + 1])) }
            q += 2 * len
            let code = String(decoding: d[q..<(q + 4)], as: UTF8.self)
            let type = String(decoding: d[(q + 4)..<(q + 8)], as: UTF8.self)
            q += 8
            let size: Int
            switch type {
            case "long", "shor", "type": size = 4
            case "bool": size = 1
            case "comp", "dutc": size = 8
            case "blob": size = Int(u32(q)); q += 4
            case "ustr": size = 2 * Int(u32(q)); q += 4
            default: throw Err("unknown type \(type)")
            }
            out.append((String(decoding: units, as: UTF16.self), code, type, d[q..<(q + size)]))
            q += size
        }
        guard u32(h + 8) == UInt32(n) else { throw Err("record count doesn't match") }
        return out
    }
}

struct Err: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

// MARK: - Main

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "write":
    guard args.count >= 9, (args.count - 6) % 3 == 0,
          let width = Int(args[3]), let height = Int(args[4]), let iconSize = Double(args[5]) else {
        FileHandle.standardError.write("Usage: make-dsstore.swift write <volume> <background-file> <width> <height> <icon-size> <name> <x> <y> ...\n".data(using: .utf8)!)
        exit(2)
    }
    let volume = URL(fileURLWithPath: args[1])
    let background = URL(fileURLWithPath: args[2])
    var records: [Record] = []

    let windowSettings: [String: Any] = [
        "ContainerShowSidebar": false, "PreviewPaneVisibility": false, "ShowPathbar": false,
        "ShowSidebar": false, "ShowStatusBar": false, "ShowTabView": false, "ShowToolbar": false,
        "SidebarWidth": 0,
        "WindowBounds": "{{200, 120}, {\(width), \(height)}}",
    ]
    records.append(Record(name: ".", code: "bwsp", type: "blob", payload: blob(try plist(windowSettings))))
    let iconView: [String: Any] = [
        "arrangeBy": "none", "backgroundType": 2,
        "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0, "iconSize": iconSize,
        "labelOnBottom": true, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
        "showIconPreview": true, "showItemInfo": false, "textSize": 13.0, "viewOptionsVersion": 1,
    ]
    records.append(Record(name: ".", code: "icvp", type: "blob", payload: blob(try plist(iconView))))
    // The background picture, as a bookmark Finder resolves when the image is
    // opened. No security scope, so no sandbox tokens go into the file.
    let bookmark = try background.bookmarkData(options: [.withoutImplicitSecurityScope],
                                               includingResourceValuesForKeys: nil, relativeTo: nil)
    records.append(Record(name: ".", code: "pBBk", type: "blob", payload: blob(bookmark)))
    records.append(Record(name: ".", code: "vSrn", type: "long", payload: be32(1)))
    records.append(Record(name: ".", code: "vstl", type: "type", payload: ascii4("icnv")))

    var i = 6
    while i + 2 < args.count {
        guard let x = UInt32(args[i + 1]), let y = UInt32(args[i + 2]) else { print("Bad position for \(args[i])"); exit(2) }
        records.append(Record(name: args[i], code: "Iloc", type: "blob",
                              payload: blob(be32(x) + be32(y) + Data([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0]))))
        i += 3
    }
    let data = buddyFile(records: sorted(records))
    try data.write(to: volume.appendingPathComponent(".DS_Store"))
    print("Wrote \(volume.appendingPathComponent(".DS_Store").path) (\(records.count) records, \(data.count) bytes)")

case "dump":
    guard args.count == 2 else { print("Usage: make-dsstore.swift dump <file>"); exit(2) }
    for (name, code, type, value) in try Reader(d: try Data(contentsOf: URL(fileURLWithPath: args[1]))).records() {
        var shown = "\(value.count) bytes"
        if type == "blob", value.starts(with: Data("bplist".utf8)),
           let p = try? PropertyListSerialization.propertyList(from: value, format: nil) {
            shown = "\(p)".replacingOccurrences(of: "\n", with: " ")
        } else if code == "Iloc" {
            let r = Reader(d: value)
            shown = "x \(r.u32(0)), y \(r.u32(4))"
        } else if code == "pBBk" {
            var stale = false
            let url = try? URL(resolvingBookmarkData: value, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale)
            shown = url.map { "bookmark → \($0.path)" } ?? "bookmark (doesn't resolve now)"
        } else if type == "long" {
            shown = "\(Reader(d: value).u32(0))"
        } else if type == "type" {
            shown = String(decoding: value, as: UTF8.self)
        }
        print("\(name)\t\(code)\t\(type)\t\(shown)")
    }

default:
    print("Usage: make-dsstore.swift write … | dump <file>")
    exit(2)
}
