import CryptoKit
import ExplorerCore
import Foundation

// mfe — a developer tool for the Mac File Explorer search engine. It isn't
// shipped in the app.
//
// It builds its index in memory each time and never saves it or touches the
// Keychain, so it leaves no list of file names on disk for other programs.
//
//   mfe build                 Scan the whole disk and report the time and size.
//   mfe search <query...>     Scan, then search.
//       --in <folder>         Only this folder and below.
//       --case                Match case.
//       --limit <n>           Number of results to print (default 30).
//   mfe check [words...]      Scan, then check every result contains its word.
//   mfe bench                 Scan, then time saving, loading and sample searches.

let args = Array(CommandLine.arguments.dropFirst())
let config = IndexConfiguration()

func fmtBytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .memory) }

func build() -> FileIndex {
    let t0 = Date()
    let idx = IndexBuilder.build(configuration: config, progress: { n in
        FileHandle.standardError.write("\rScanning… \(n) entries".data(using: .utf8)!)
    })!
    // Desktop, Documents and the like are left out of the first pass in case
    // macOS asks for permission; add them now.
    idx.refresh(directories: config.promptProtectedFolders.map { (path: $0, recursive: true) }, configuration: config)
    let secs = Date().timeIntervalSince(t0)
    FileHandle.standardError.write("\n".data(using: .utf8)!)
    print("Indexed \(idx.liveCount) files and folders in \(String(format: "%.1f", secs)) s, memory \(fmtBytes(idx.memoryBytes))")
    print("Full Disk Access: \(FileIndex.hasFullDiskAccess ? "yes" : "no")")
    return idx
}

func timeSearch(_ q: String, _ opts: SearchOptions, in idx: FileIndex) -> (SearchResult, Double) {
    let t0 = CFAbsoluteTimeGetCurrent()
    let r = SearchEngine.search(q, options: opts, in: idx)!
    return (r, (CFAbsoluteTimeGetCurrent() - t0) * 1000)
}

switch args.first {
case "build":
    _ = build()

case "search":
    var opts = SearchOptions()
    var limit = 30
    var words: [String] = []
    var i = 1
    while i < args.count {
        switch args[i] {
        case "--case": opts.matchCase = true
        case "--in": i += 1; opts.scopePath = SearchQuery.expandPath(args[i])
        case "--limit": i += 1; limit = Int(args[i]) ?? limit
        default: words.append(args[i])
        }
        i += 1
    }
    let idx = build()
    let (r, ms) = timeSearch(words.joined(separator: " "), opts, in: idx)
    for w in r.warnings { print("warning: \(w.english)") }
    for p in r.paths(limit: limit) { print(p) }
    print("— \(r.count) results in \(String(format: "%.1f", ms)) ms")

case "check":
    // Runs each search and checks every result's name with a separate, slow
    // test, in every sort order. Prints any result that doesn't contain the term.
    let terms = args.count > 1 ? Array(args.dropFirst()) : ["report", "budget", "invoice", "photo", "test", "2024", "readme", "plan", "a"]
    let idx = build()
    var bad = 0
    for term in terms {
        let needle = NameFolding.fold(term)
        guard let r = SearchEngine.search(term, options: SearchOptions(), in: idx) else { continue }
        for key in ResultSortKey.allCases {
            let sorted = key == .relevance ? r : r.sorted(by: key, ascending: true, relevanceOrder: r.items)
            var wrong: [String] = []
            for i in 0..<sorted.count {
                let name = sorted.info(at: i).name
                if NameFolding.fold(name).withUnsafeBufferPointer({ h in
                    needle.withUnsafeBufferPointer { n in memmem(h.baseAddress, h.count, n.baseAddress, n.count) == nil }
                }) { wrong.append(name) }
            }
            if sorted.count != r.count { print("\(term) [\(key)]: \(sorted.count) results, expected \(r.count)") }
            if !wrong.isEmpty {
                bad += wrong.count
                print("\(term) [\(key)]: \(wrong.count) of \(sorted.count) results lack the term, e.g. \(wrong.prefix(5))")
            }
        }
        var anywhere = SearchOptions()
        anywhere.matchInsideWords = true
        let all = SearchEngine.search(term, options: anywhere, in: idx)?.count ?? 0
        print("\(term): \(r.count) results checked (\(all) with Match Inside Words)")
    }
    print(bad == 0 ? "All results contain their term." : "\(bad) wrong results.")

case "scan":
    for root in args.dropFirst() {
        let t0 = Date()
        let idx = IndexBuilder.build(configuration: IndexConfiguration(roots: [root]))!
        print(String(format: "%-40@ %9d entries %7.1f s", root as NSString, idx.liveCount, Date().timeIntervalSince(t0)))
    }

case "bench":
    let idx = build()
    let benchKey = SymmetricKey(size: .bits256)
    let benchDir = FileManager.default.temporaryDirectory.appendingPathComponent("mfe-bench-\(UUID().uuidString)")
    let benchFile = benchDir.appendingPathComponent("index.bin")
    defer { try? FileManager.default.removeItem(at: benchDir) }
    let t0 = Date()
    try IndexStore.save(idx, to: benchFile, key: benchKey)
    print("Save (encrypted): \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")
    let t1 = Date()
    _ = try IndexStore.load(from: benchFile, key: benchKey)
    print("Load (decrypt): \(String(format: "%.2f", Date().timeIntervalSince(t1))) s")
    for q in ["a", "e", "report", "readme", "png", "*.pdf", "ext:jpg;png", "kind:image", "size:>100mb",
              "dm:today", "projects/readme", "swift main", "zzzzqqq", "謝罪", "cafe", "(invoice OR receipt) 2024",
              #"regex:^IMG_\d{4}\.(jpe?g|heic)$"#, #"report regex:\d{4}"#] {
        let (r, ms) = timeSearch(q, SearchOptions(), in: idx)
        print(String(format: "%-18@ %9d results %8.1f ms", q as NSString, r.count, ms))
    }
    var opts = SearchOptions()
    opts.scopePath = NSHomeDirectory()
    let (r, ms) = timeSearch("ext:pdf", opts, in: idx)
    print(String(format: "%-18@ %9d results %8.1f ms", "ext:pdf in ~" as NSString, r.count, ms))
    let (r2, _) = timeSearch("e", SearchOptions(), in: idx)
    let t2 = CFAbsoluteTimeGetCurrent()
    _ = r2.sorted(by: .name, ascending: true)
    print(String(format: "sort %d by name: %.0f ms", r2.count, (CFAbsoluteTimeGetCurrent() - t2) * 1000))
    let t3 = CFAbsoluteTimeGetCurrent()
    let g = r2.groupedByFolder(limit: .max)
    print(String(format: "group %d by folder (%d folders): %.0f ms", r2.count, g?.folders.count ?? 0,
                 (CFAbsoluteTimeGetCurrent() - t3) * 1000))
    for folder in ["/", NSHomeDirectory(), NSHomeDirectory() + "/Library"] {
        let t4 = CFAbsoluteTimeGetCurrent()
        let totals = idx.folderTotals(inside: folder) ?? [:]
        print(String(format: "folder sizes inside %@ (%d folders): %.0f ms", folder as NSString, totals.count,
                     (CFAbsoluteTimeGetCurrent() - t4) * 1000))
    }

default:
    print("""
    usage: mfe build
           mfe search <query...> [--in <folder>] [--case] [--limit <n>]
           mfe check [words...]
           mfe bench
    """)
}
