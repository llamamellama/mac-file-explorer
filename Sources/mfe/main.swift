import CryptoKit
import ExplorerCore
import Foundation

// mfe — command-line access to the Mac File Explorer index.
//
//   mfe build                 Scan the whole disk and save the index.
//   mfe search <query...>     Search the saved index (builds it first if missing).
//       --in <folder>         Only this folder and below.
//       --case                Match case.
//       --limit <n>           Number of results to print (default 30).
//   mfe bench                 Build, then time a set of sample queries.

let args = Array(CommandLine.arguments.dropFirst())
let cacheURL = IndexLocations.cliCacheURL
let config = IndexConfiguration()
let key: SymmetricKey? = try? IndexKeychain.key(account: "mfe-cli")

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

func loadOrBuild() -> FileIndex {
    if let idx = try? IndexStore.load(from: cacheURL, key: key) { return idx }
    let idx = build()
    if let key { try? IndexStore.save(idx, to: cacheURL, key: key) }
    return idx
}

func timeSearch(_ q: String, _ opts: SearchOptions, in idx: FileIndex) -> (SearchResult, Double) {
    let t0 = CFAbsoluteTimeGetCurrent()
    let r = SearchEngine.search(q, options: opts, in: idx)!
    return (r, (CFAbsoluteTimeGetCurrent() - t0) * 1000)
}

switch args.first {
case "build":
    let idx = build()
    let t0 = Date()
    guard let key else { print("No Keychain key; not saving."); exit(1) }
    try IndexStore.save(idx, to: cacheURL, key: key)
    print("Saved (encrypted) to \(cacheURL.path) in \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")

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
    let idx = loadOrBuild()
    let (r, ms) = timeSearch(words.joined(separator: " "), opts, in: idx)
    for w in r.warnings { print("warning: \(w)") }
    for p in r.paths(limit: limit) { print(p) }
    print("— \(r.count) results in \(String(format: "%.1f", ms)) ms")

case "scan":
    for root in args.dropFirst() {
        let t0 = Date()
        let idx = IndexBuilder.build(configuration: IndexConfiguration(roots: [root]))!
        print(String(format: "%-40@ %9d entries %7.1f s", root as NSString, idx.liveCount, Date().timeIntervalSince(t0)))
    }

case "bench":
    let idx = build()
    let benchKey = SymmetricKey(size: .bits256)
    let benchFile = FileManager.default.temporaryDirectory.appendingPathComponent("mfe-bench-\(UUID().uuidString).bin")
    defer { try? FileManager.default.removeItem(at: benchFile) }
    let t0 = Date()
    try IndexStore.save(idx, to: benchFile, key: benchKey)
    print("Save (encrypted): \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")
    let t1 = Date()
    _ = try IndexStore.load(from: benchFile, key: benchKey)
    print("Load (decrypt): \(String(format: "%.2f", Date().timeIntervalSince(t1))) s")
    for q in ["a", "e", "report", "readme", "png", "*.pdf", "ext:jpg;png", "kind:image", "size:>100mb",
              "dm:today", "projects/readme", "swift main", "zzzzqqq", "謝罪"] {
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

default:
    print("""
    usage: mfe build
           mfe search <query...> [--in <folder>] [--case] [--limit <n>]
           mfe bench
    """)
}
