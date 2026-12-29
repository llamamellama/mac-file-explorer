import Foundation

public struct SearchOptions: Sendable, Equatable {
    public var matchCase = false
    /// Match every plain word against the full path, not just the name.
    public var matchPath = false
    public var includeHidden = true
    /// Include system folders, ~/Library and the inside of app bundles.
    public var includeSystem = true
    /// Let a word match inside another word ("plan" finds "explanation").
    /// Off: a word must start the name or a word in it, as in Windows.
    /// Text in scripts without spaces (Japanese, Chinese) matches anywhere.
    public var matchInsideWords = false
    /// Limit results to this folder and everything below it.
    public var scopePath: String?
    /// For `tag:` words: the paths of the items with each tag, keyed by the
    /// folded pattern. Nil means ask Spotlight when the search runs; tests
    /// fill it in.
    public var taggedPaths: [String: [String]]?

    public init() {}
}

public enum ResultSortKey: String, Sendable, CaseIterable {
    case relevance, name, folder, size, modified, created, kind
}

/// The matches for one query, as entry indices into `index`.
public final class SearchResult: @unchecked Sendable {
    public let index: FileIndex
    public let items: [Int32]
    public let elapsed: TimeInterval
    public let generation: UInt64
    public let warnings: [SearchWarning]
    public let sortKey: ResultSortKey
    public let ascending: Bool

    init(index: FileIndex, items: [Int32], elapsed: TimeInterval, generation: UInt64, warnings: [SearchWarning],
         sortKey: ResultSortKey = .relevance, ascending: Bool = true) {
        self.index = index
        self.items = items
        self.elapsed = elapsed
        self.generation = generation
        self.warnings = warnings
        self.sortKey = sortKey
        self.ascending = ascending
    }

    public var count: Int { items.count }

    public func info(at row: Int) -> EntryInfo { index.info(items[row]) }

    public func paths(limit: Int = .max) -> [String] {
        index.lock.read { items.prefix(limit).map { index.pathUnlocked(Int($0)) } }
    }

    /// The most matches that can be grouped by folder; past this the list
    /// stays flat, so a huge result doesn't make thousands of headers.
    public static let groupingLimit = 50_000

    /// The same matches with those in one folder next to each other. Folders
    /// come in the order of their first match, so the best match still leads,
    /// and matches keep their order inside a folder. Nil past `limit`.
    public func groupedByFolder(limit: Int = SearchResult.groupingLimit) -> (result: SearchResult, folders: [(path: String, range: Range<Int>)])? {
        guard items.count <= limit else { return nil }
        let idx = index
        return idx.lock.read {
            var group: [Int32: Int] = [:]
            var parents: [Int32] = []
            var buckets: [[Int32]] = []
            for i in items {
                let p = idx.entries[Int(i)].parent
                if let g = group[p] {
                    buckets[g].append(i)
                } else {
                    group[p] = buckets.count
                    parents.append(p)
                    buckets.append([i])
                }
            }
            var out: [Int32] = []
            out.reserveCapacity(items.count)
            var folders: [(path: String, range: Range<Int>)] = []
            for (k, bucket) in buckets.enumerated() {
                let path = parents[k] >= 0 ? idx.pathUnlocked(Int(parents[k])) : ""
                folders.append((path, out.count..<(out.count + bucket.count)))
                out.append(contentsOf: bucket)
            }
            return (SearchResult(index: idx, items: out, elapsed: elapsed, generation: generation, warnings: warnings,
                                 sortKey: sortKey, ascending: ascending), folders)
        }
    }

    /// Returns the same matches in a different order. Relevance order is the original.
    public func sorted(by key: ResultSortKey, ascending: Bool, relevanceOrder: [Int32]? = nil) -> SearchResult {
        let idx = index
        var out: [Int32]
        if key == .relevance {
            out = relevanceOrder ?? items
            if !ascending { out.reverse() }
        } else {
            out = idx.lock.read { SearchEngine.sort(items, by: key, ascending: ascending, in: idx) }
        }
        return SearchResult(index: idx, items: out, elapsed: elapsed, generation: generation, warnings: warnings,
                            sortKey: key, ascending: ascending)
    }
}

/// Runs queries against a `FileIndex`.
public enum SearchEngine {
    /// Parses and runs a query. Returns nil if cancelled.
    public static func search(_ text: String, options: SearchOptions, in index: FileIndex,
                              cancel: CancellationFlag? = nil) -> SearchResult? {
        search(SearchQuery.parse(text), options: options, in: index, cancel: cancel)
    }

    public static func search(_ query: SearchQuery, options: SearchOptions, in index: FileIndex,
                              cancel: CancellationFlag? = nil) -> SearchResult? {
        let start = CFAbsoluteTimeGetCurrent()
        // Tags come from Spotlight, before the index is locked.
        let patterns = query.tagPatterns
        var tagged = options.taggedPaths ?? [:]
        var tagsComplete = true
        if options.taggedPaths == nil && !patterns.isEmpty {
            if cancel?.isCancelled == true { return nil }
            let lookup = FinderTags.paths(matching: patterns, scope: query.scopePath ?? options.scopePath, cancel: cancel)
            tagged = lookup.paths
            tagsComplete = lookup.complete
            if cancel?.isCancelled == true { return nil }
        }
        return index.lock.read { () -> SearchResult? in
            var warnings = query.warnings
            if !tagsComplete { warnings.append(.tagsIncomplete) }
            let compiled = CompiledQuery(query, options: options)
            compiled.resolveTags(tagged, in: index)
            if let scope = query.scopePath ?? options.scopePath {
                if let s = index.lookupUnlocked(path: scope).found {
                    if index.entries[Int(s)].parent >= 0 { compiled.scope = s }
                } else {
                    warnings.append(.folderNotIndexed(scope))
                    return SearchResult(index: index, items: [], elapsed: 0, generation: index.generation, warnings: warnings)
                }
            }
            guard compiled.groupCount > 0 || compiled.scope != nil else {
                return SearchResult(index: index, items: [], elapsed: 0, generation: index.generation, warnings: warnings)
            }

            var keys: [UInt64]
            if compiled.scope != nil && compiled.driver == nil {
                guard let k = runOverSubtree(compiled, index: index, cancel: cancel) else { return nil }
                keys = k
            } else {
                guard let k = runParallel(compiled, index: index, cancel: cancel) else { return nil }
                keys = k
            }
            if cancel?.isCancelled == true { return nil }
            keys.sort()
            let items = keys.map { Int32(truncatingIfNeeded: $0 & 0xFFFF_FFFF) }
            return SearchResult(index: index, items: items, elapsed: CFAbsoluteTimeGetCurrent() - start,
                                generation: index.generation, warnings: warnings)
        }
    }

    // MARK: - Execution

    static func runParallel(_ q: CompiledQuery, index: FileIndex, cancel: CancellationFlag?) -> [UInt64]? {
        let n = index.entries.count
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let chunks = max(1, min(cores * 4, n / 20_000))
        var partial = [[UInt64]](repeating: [], count: chunks)
        partial.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                let lo = n * c / chunks
                let hi = n * (c + 1) / chunks
                let m = Matcher(q, index: index)
                defer { m.release() }
                var local: [UInt64] = []
                if let driver = q.driver {
                    m.scanWithDriver(driver, lo: lo, hi: hi, into: &local, cancel: cancel)
                } else {
                    var i = lo
                    while i < hi {
                        if i & 4095 == 0, cancel?.isCancelled == true { break }
                        if let key = m.evaluate(i, skipGroup: -1) { local.append(key) }
                        i += 1
                    }
                }
                out[c] = local
            }
        }
        if cancel?.isCancelled == true { return nil }
        var all: [UInt64] = []
        all.reserveCapacity(partial.reduce(0) { $0 + $1.count })
        for p in partial { all.append(contentsOf: p) }
        return all
    }

    static func runOverSubtree(_ q: CompiledQuery, index: FileIndex, cancel: CancellationFlag?) -> [UInt64]? {
        guard let scope = q.scope else { return [] }
        let m = Matcher(q, index: index)
        defer { m.release() }
        var out: [UInt64] = []
        var stack = index.childrenUnlocked(Int(scope))
        var steps = 0
        while let c = stack.popLast() {
            steps += 1
            if steps & 4095 == 0, cancel?.isCancelled == true { return nil }
            let i = Int(c)
            if let key = m.evaluate(i, skipGroup: -1, checkScope: false) { out.append(key) }
            let e = index.entries[i]
            if e.isDirectory {
                if !q.includeHidden && e.has(.hiddenTree) { continue }
                stack.append(contentsOf: index.childrenUnlocked(i))
            }
        }
        return out
    }

    // MARK: - Sorting

    static func sort(_ items: [Int32], by key: ResultSortKey, ascending: Bool, in index: FileIndex) -> [Int32] {
        let entries = index.entries.base
        let foldedBase = index.folded.base
        func nameLess(_ a: Int32, _ b: Int32) -> Bool {
            let ea = entries[Int(a)], eb = entries[Int(b)]
            let x = UnsafeBufferPointer(start: foldedBase + Int(ea.foldOff), count: Int(ea.foldLen))
            let y = UnsafeBufferPointer(start: foldedBase + Int(eb.foldOff), count: Int(eb.foldLen))
            let c = memcmp(x.baseAddress!, y.baseAddress!, min(x.count, y.count))
            if c != 0 { return c < 0 }
            if x.count != y.count { return x.count < y.count }
            return a < b
        }
        var out = items
        switch key {
        case .relevance:
            break
        case .name:
            out.sort(by: nameLess)
        case .size:
            out.sort { a, b in
                let x = entries[Int(a)].size, y = entries[Int(b)].size
                return x != y ? x < y : nameLess(a, b)
            }
        case .modified:
            out.sort { a, b in
                let x = entries[Int(a)].mtime, y = entries[Int(b)].mtime
                return x != y ? x < y : nameLess(a, b)
            }
        case .created:
            out.sort { a, b in
                let x = entries[Int(a)].ctime, y = entries[Int(b)].ctime
                return x != y ? x < y : nameLess(a, b)
            }
        case .kind:
            func kindKey(_ i: Int32) -> (Int, UInt64) {
                let e = entries[Int(i)]
                if e.isDirectory && !e.has(.package) { return (0, 0) }
                return (1, Matcher.extKey(UnsafeBufferPointer(start: foldedBase + Int(e.foldOff), count: Int(e.foldLen))) ?? 0)
            }
            out.sort { a, b in
                let x = kindKey(a), y = kindKey(b)
                if x.0 != y.0 { return x.0 < y.0 }
                return x.1 != y.1 ? x.1 < y.1 : nameLess(a, b)
            }
        case .folder:
            var cache: [Int32: [UInt8]] = [:]
            func parentPath(_ i: Int32) -> [UInt8] {
                let p = entries[Int(i)].parent
                if let cached = cache[p] { return cached }
                let s = Array(index.pathUnlocked(Int(p)).lowercased().utf8)
                cache[p] = s
                return s
            }
            out.sort { a, b in
                let x = parentPath(a), y = parentPath(b)
                if x != y { return x.lexicographicallyPrecedes(y) }
                return nameLess(a, b)
            }
        }
        if !ascending { out.reverse() }
        return out
    }
}

// MARK: - Compiled query

/// A query turned into flat, reference-free data so that eight threads can
/// read it without fighting over reference counts.
final class CompiledQuery {
    enum Op: UInt8 { case name, path, ext, kind, size, modified, created, regex, tag }
    enum KindCode: UInt8 { case folder, file, app, byExtension }

    struct Atom {
        var op: Op
        var wildcard = false
        var negated = false
        var kindCode: KindCode = .byExtension
        var pattern = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
        var keys = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
        /// Extensions longer than 8 bytes, each followed by a 0 byte.
        var longExts = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
        var sizeRange: ClosedRange<UInt64> = 0...0
        var timeRange: ClosedRange<Int64> = 0...0
        /// Position in `regexPatterns`.
        var regexIndex = -1
        /// Position in `tagPatterns`.
        var tagIndex = -1
    }

    struct Driver {
        var literal: UnsafeBufferPointer<UInt8>
        var group: Int
        /// The driver hit alone proves the group matches (plain, not wildcard).
        var satisfiesGroup: Bool
    }

    private var allocations: [UnsafeMutableRawPointer] = []
    private(set) var atoms = UnsafeMutableBufferPointer<Atom>(start: nil, count: 0)
    /// Group g is atoms[groupStart[g] ..< groupStart[g + 1]].
    private(set) var groupStart = UnsafeMutableBufferPointer<Int>(start: nil, count: 0)
    var groupCount: Int { max(0, groupStart.count - 1) }
    let useFolded: Bool
    let includeHidden: Bool
    let includeSystem: Bool
    let wordStartsOnly: Bool
    var scope: Int32?
    private(set) var driver: Driver?
    private(set) var primary: UnsafeBufferPointer<UInt8>?
    /// Patterns for regex: atoms. Each matching thread compiles its own copy.
    private(set) var regexPatterns: [String] = []
    let regexFlags: Int32
    /// Patterns for tag: atoms, and for each one a bit per index entry
    /// saying whether that item has the tag.
    private(set) var tagPatterns: [String] = []
    private(set) var tagBits = UnsafeMutablePointer<UInt64>(bitPattern: 0)
    private(set) var tagWords = 0

    deinit { for p in allocations { free(p) } }

    private func copy<T>(_ array: [T]) -> UnsafeBufferPointer<T> {
        guard !array.isEmpty else { return UnsafeBufferPointer(start: nil, count: 0) }
        let p = malloc(array.count * MemoryLayout<T>.stride)!.bindMemory(to: T.self, capacity: array.count)
        allocations.append(UnsafeMutableRawPointer(p))
        _ = UnsafeMutableBufferPointer(start: p, count: array.count).initialize(from: array)
        return UnsafeBufferPointer(start: p, count: array.count)
    }

    init(_ query: SearchQuery, options: SearchOptions) {
        useFolded = !options.matchCase
        includeHidden = options.includeHidden
        includeSystem = options.includeSystem
        wordStartsOnly = !options.matchInsideWords
        regexFlags = RegexCheck.flags(matchCase: options.matchCase)

        var flat: [Atom] = []
        var starts: [Int] = []
        var driverInfo: (literal: [UInt8], group: Int, satisfies: Bool)?
        var primaryBytes: [UInt8]?
        // Match Case compares names byte for byte, and macOS usually stores
        // "é" as "e" plus an accent mark. So a typed accent is also tried in
        // that form: in the same group when wanted, as its own group when
        // excluded (neither form may appear).
        var excludedForms: [Atom] = []

        for g in query.groups {
            let before = flat.count
            for a in g {
                switch a.test {
                case let .text(folded, exact, wildcard, field):
                    var pattern = options.matchCase ? exact : folded
                    if pattern.isEmpty { continue }
                    let isPath = field == .path || options.matchPath
                    if isPath && wildcard, let first = pattern.first, first != UInt8(ascii: "*"), first != UInt8(ascii: "/") {
                        pattern.insert(UInt8(ascii: "*"), at: 0)
                    }
                    var atom = Atom(op: isPath ? .path : .name)
                    atom.wildcard = wildcard
                    atom.negated = a.negated
                    atom.pattern = copy(pattern)
                    flat.append(atom)
                    if options.matchCase {
                        let decomposed = Array(String(decoding: pattern, as: UTF8.self).decomposedStringWithCanonicalMapping.utf8)
                        if decomposed != pattern {
                            var alt = atom
                            alt.pattern = copy(decomposed)
                            if a.negated { excludedForms.append(alt) } else { flat.append(alt) }
                        }
                    }
                case let .ext(list):
                    var keys: [UInt64] = []
                    var long: [UInt8] = []
                    for e in list {
                        if let k = Matcher.packKey(e) { keys.append(k) } else { long += e + [0] }
                    }
                    var atom = Atom(op: .ext)
                    atom.negated = a.negated
                    atom.keys = copy(keys)
                    atom.longExts = copy(long)
                    flat.append(atom)
                case let .kind(k):
                    var atom = Atom(op: .kind)
                    atom.negated = a.negated
                    switch k {
                    case .folder: atom.kindCode = .folder
                    case .file: atom.kindCode = .file
                    case .app: atom.kindCode = .app
                    default: atom.kindCode = .byExtension
                    }
                    atom.keys = copy(k.extensions.compactMap { Matcher.packKey(Array($0.utf8)) })
                    flat.append(atom)
                case let .size(r):
                    var atom = Atom(op: .size)
                    atom.negated = a.negated
                    atom.sizeRange = r
                    flat.append(atom)
                case let .modified(r):
                    var atom = Atom(op: .modified)
                    atom.negated = a.negated
                    atom.timeRange = r
                    flat.append(atom)
                case let .created(r):
                    var atom = Atom(op: .created)
                    atom.negated = a.negated
                    atom.timeRange = r
                    flat.append(atom)
                case let .regex(pattern):
                    var atom = Atom(op: .regex)
                    atom.negated = a.negated
                    atom.regexIndex = regexPatterns.count
                    regexPatterns.append(pattern)
                    flat.append(atom)
                case let .tag(pattern):
                    var atom = Atom(op: .tag)
                    atom.negated = a.negated
                    if let k = tagPatterns.firstIndex(of: pattern) {
                        atom.tagIndex = k
                    } else {
                        atom.tagIndex = tagPatterns.count
                        tagPatterns.append(pattern)
                    }
                    flat.append(atom)
                }
            }
            guard flat.count > before else { continue }
            let gi = starts.count
            starts.append(before)
            // The longest plain name term drives a memmem scan.
            if flat.count - before == 1, !g[0].negated, flat[before].op == .name,
               case let .text(folded, exact, wildcard, _) = g[0].test {
                let pattern = options.matchCase ? exact : folded
                let literal = wildcard ? CompiledQuery.longestLiteral(pattern) : pattern
                if !literal.isEmpty && literal.count > (driverInfo?.literal.count ?? 0) {
                    // A hit proves the group matched only when any position counts.
                    driverInfo = (literal, gi, !wildcard && options.matchInsideWords)
                }
                if primaryBytes == nil && !wildcard { primaryBytes = pattern }
            }
        }
        for alt in excludedForms {
            starts.append(flat.count)
            flat.append(alt)
        }
        starts.append(flat.count)

        let atomPtr = UnsafeMutablePointer<Atom>.allocate(capacity: max(flat.count, 1))
        atomPtr.initialize(from: flat, count: flat.count)
        allocations.append(UnsafeMutableRawPointer(atomPtr))
        atoms = UnsafeMutableBufferPointer(start: atomPtr, count: flat.count)
        let startPtr = UnsafeMutablePointer<Int>.allocate(capacity: starts.count)
        startPtr.initialize(from: starts, count: starts.count)
        allocations.append(UnsafeMutableRawPointer(startPtr))
        groupStart = UnsafeMutableBufferPointer(start: startPtr, count: starts.count)

        if let d = driverInfo { driver = Driver(literal: copy(d.literal), group: d.group, satisfiesGroup: d.satisfies) }
        if let p = primaryBytes { primary = copy(p) }
    }

    /// Marks the items with each tag. Call with the index locked.
    func resolveTags(_ tagged: [String: [String]], in index: FileIndex) {
        guard !tagPatterns.isEmpty else { return }
        tagWords = (index.entries.count + 63) / 64
        guard let p = calloc(max(1, tagPatterns.count * tagWords), MemoryLayout<UInt64>.stride) else { return }
        allocations.append(p)
        let bits = p.bindMemory(to: UInt64.self, capacity: tagPatterns.count * tagWords)
        tagBits = bits
        let cache = ChildNameCache()
        for (k, pattern) in tagPatterns.enumerated() {
            for path in tagged[pattern] ?? [] {
                // Exactly that name: Spotlight gives the path as it is on disk.
                guard let id = index.lookupUnlocked(path: path, exact: true, cache: cache).found, id >= 0,
                      Int(id) < index.entries.count else { continue }
                bits[k * tagWords + Int(id) >> 6] |= 1 << UInt64(Int(id) & 63)
            }
        }
    }

    static func longestLiteral(_ p: [UInt8]) -> [UInt8] {
        var best: ArraySlice<UInt8> = []
        for part in p.split(whereSeparator: { $0 == UInt8(ascii: "*") || $0 == UInt8(ascii: "?") })
        where part.count > best.count {
            best = part
        }
        return Array(best)
    }
}

// MARK: - Matcher

/// Per-thread matching state. Holds only raw pointers and scalars.
struct Matcher {
    let atoms: UnsafeMutableBufferPointer<CompiledQuery.Atom>
    let groupStart: UnsafeMutableBufferPointer<Int>
    let groupCount: Int
    let useFolded: Bool
    let includeHidden: Bool
    let includeSystem: Bool
    let wordStartsOnly: Bool
    let scope: Int32
    let primary: UnsafeBufferPointer<UInt8>
    let entries: UnsafeMutablePointer<IndexEntry>
    let entryCount: Int
    let foldedBase: UnsafeMutablePointer<UInt8>
    let foldedCount: Int
    let namesBase: UnsafeMutablePointer<UInt8>
    let namesCount: Int
    private let pathBuf: UnsafeMutablePointer<UInt8>
    private let pathCap = 16_384
    private let chain: UnsafeMutablePointer<Int32>
    private let chainCap = 2048
    /// This thread's compiled regex: patterns; a nil slot never matches.
    private let regexes: UnsafeMutablePointer<regex_t>
    private let regexOK: UnsafeMutablePointer<Bool>
    private let regexCount: Int
    private let tagBits: UnsafeMutablePointer<UInt64>?
    private let tagWords: Int

    init(_ q: CompiledQuery, index: FileIndex) {
        atoms = q.atoms
        groupStart = q.groupStart
        groupCount = q.groupCount
        useFolded = q.useFolded
        includeHidden = q.includeHidden
        includeSystem = q.includeSystem
        wordStartsOnly = q.wordStartsOnly
        scope = q.scope ?? -1
        primary = q.primary ?? UnsafeBufferPointer(start: nil, count: 0)
        entries = index.entries.base
        entryCount = index.entries.count
        foldedBase = index.folded.base
        foldedCount = index.folded.count
        namesBase = index.names.base
        namesCount = index.names.count
        pathBuf = .allocate(capacity: pathCap)
        chain = .allocate(capacity: chainCap)
        regexCount = q.regexPatterns.count
        tagBits = q.tagBits
        tagWords = q.tagWords
        regexes = .allocate(capacity: max(regexCount, 1))
        regexOK = .allocate(capacity: max(regexCount, 1))
        for (k, pattern) in q.regexPatterns.enumerated() {
            regexOK[k] = regcomp(regexes + k, pattern, q.regexFlags) == 0
        }
    }

    func release() {
        pathBuf.deallocate()
        chain.deallocate()
        for k in 0..<regexCount where regexOK[k] { regfree(regexes + k) }
        regexes.deallocate()
        regexOK.deallocate()
    }

    @inline(__always) func nameSlice(_ e: IndexEntry) -> UnsafeBufferPointer<UInt8> {
        useFolded
            ? UnsafeBufferPointer(start: foldedBase + Int(e.foldOff), count: Int(e.foldLen))
            : UnsafeBufferPointer(start: namesBase + Int(e.nameOff), count: Int(e.nameLen))
    }

    static func packKey(_ bytes: [UInt8]) -> UInt64? {
        guard !bytes.isEmpty, bytes.count <= 8 else { return nil }
        var k: UInt64 = 0
        for (i, b) in bytes.enumerated() { k |= UInt64(b) << (8 * UInt64(i)) }
        return k
    }

    /// The packed extension of a folded name, or nil if none or longer than 8 bytes.
    @inline(__always) static func extKey(_ name: UnsafeBufferPointer<UInt8>) -> UInt64? {
        guard let r = extRange(name), r.count <= 8 else { return nil }
        var k: UInt64 = 0
        var shift: UInt64 = 0
        for i in r {
            k |= UInt64(name[i]) << shift
            shift += 8
        }
        return k
    }

    @inline(__always) static func extRange(_ name: UnsafeBufferPointer<UInt8>) -> Range<Int>? {
        var i = name.count - 1
        while i > 0 {
            if name[i] == UInt8(ascii: ".") {
                return i + 1 < name.count ? (i + 1)..<name.count : nil
            }
            i -= 1
        }
        return nil
    }

    /// Scans the name buffer for the driver literal within entries lo..<hi.
    func scanWithDriver(_ d: CompiledQuery.Driver, lo: Int, hi: Int, into out: inout [UInt64],
                        cancel: CancellationFlag?) {
        guard lo < hi, let pat = d.literal.baseAddress else { return }
        let patLen = d.literal.count
        let buf = useFolded ? foldedBase : namesBase
        let bufCount = useFolded ? foldedCount : namesCount
        let folded = useFolded
        let ents = entries
        @inline(__always) func off(_ i: Int) -> Int { Int(folded ? ents[i].foldOff : ents[i].nameOff) }
        @inline(__always) func len(_ i: Int) -> Int { Int(folded ? ents[i].foldLen : ents[i].nameLen) }

        let endOff = hi < entryCount ? off(hi) : bufCount
        var p = off(lo)
        var low = lo
        var hits = 0
        let skip = d.satisfiesGroup ? d.group : -1
        while p < endOff {
            guard let hitRaw = memmem(buf + p, endOff - p, pat, patLen) else { break }
            let hitOff = UnsafeRawPointer(hitRaw) - UnsafeRawPointer(buf)
            // Largest entry index in [low, hi) whose name starts at or before the hit.
            var a = low, b = hi - 1
            while a < b {
                let mid = (a + b + 1) >> 1
                if off(mid) <= hitOff { a = mid } else { b = mid - 1 }
            }
            if let key = evaluate(a, skipGroup: skip) { out.append(key) }
            p = off(a) + len(a) + 1
            low = a + 1
            hits += 1
            if hits & 1023 == 0, cancel?.isCancelled == true { break }
            if low >= hi { break }
        }
    }

    /// Returns a sort key if entry `i` matches.
    @inline(__always)
    func evaluate(_ i: Int, skipGroup: Int, checkScope: Bool = true) -> UInt64? {
        let e = entries[i]
        if e.flags & EntryFlags.deleted.rawValue != 0 || e.parent < 0 { return nil }
        if !includeHidden && e.flags & EntryFlags.hiddenTree.rawValue != 0 { return nil }
        if !includeSystem && e.flags & EntryFlags.lowPriority.rawValue != 0 { return nil }

        var g = 0
        while g < groupCount {
            if g != skipGroup {
                var any = false
                var k = groupStart[g]
                let end = groupStart[g + 1]
                while k < end {
                    let atom = atoms[k]
                    if test(atom, i, e) != atom.negated {
                        any = true
                        break
                    }
                    k += 1
                }
                if !any { return nil }
            }
            g += 1
        }

        if checkScope && scope >= 0 {
            var cur = e.parent
            while cur >= 0 && cur != scope { cur = entries[Int(cur)].parent }
            if cur != scope { return nil }
        }

        // Score: how well the name matches comes first (exact 24, starts with
        // the term 16, a word starts with it 8, only inside a word 0), then
        // whether it's the user's own file (4) rather than a system file.
        var score: UInt64 = e.flags & EntryFlags.lowPriority.rawValue == 0 ? 4 : 0
        if let p = primary.baseAddress, primary.count > 0 {
            score += UInt64(matchQuality(e, p, primary.count)) * 8
        }
        let nameLen = UInt64(min(Int(e.nameLen), 255))
        return ((31 - score) << 40) | (nameLen << 32) | UInt64(UInt32(i))
    }

    /// 3: the whole name, or the name before its extension. 2: the name starts
    /// with the term. 1: a word in the name starts with it ("Test plan",
    /// "unit-tests", "MyTestCase", "IMG2024"). 0: only inside a word ("latest").
    /// Every place the term appears counts, so "latest test" scores 1.
    @inline(__always)
    func matchQuality(_ e: IndexEntry, _ p: UnsafePointer<UInt8>, _ n: Int) -> Int {
        let name = nameSlice(e)
        guard n > 0, n <= name.count, let base = name.baseAddress else { return 0 }
        if memcmp(base, p, n) == 0 {
            return name.count == n || name[n] == UInt8(ascii: ".") ? 3 : 2
        }
        let exact = exactAligned(e, name)
        var start = 1
        while start + n <= name.count {
            guard let r = memmem(base + start, name.count - start, p, n) else { break }
            let pos = UnsafeRawPointer(r) - UnsafeRawPointer(base)
            if Matcher.isWordStart(name, exact, pos) { return 1 }
            start = pos + 1
        }
        return 0
    }

    /// Whether `needle` starts the name or one of the words in it.
    @inline(__always)
    func containsAtWordStart(_ e: IndexEntry, _ name: UnsafeBufferPointer<UInt8>,
                             _ needle: UnsafeBufferPointer<UInt8>) -> Bool {
        let n = needle.count
        guard n > 0 else { return true }
        guard n <= name.count, let base = name.baseAddress, let p = needle.baseAddress else { return false }
        let exact = exactAligned(e, name)
        var start = 0
        while start + n <= name.count {
            guard let r = memmem(base + start, name.count - start, p, n) else { return false }
            let pos = UnsafeRawPointer(r) - UnsafeRawPointer(base)
            if pos == 0 || Matcher.isWordStart(name, exact, pos) { return true }
            start = pos + 1
        }
        return false
    }

    /// The exact name, which shows capital letters for camelCase, when its
    /// bytes line up with `name` (folding kept the length). Otherwise nil.
    @inline(__always)
    func exactAligned(_ e: IndexEntry, _ name: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8>? {
        if !useFolded { return name }
        guard e.nameLen == e.foldLen else { return nil }
        return UnsafeBufferPointer(start: namesBase + Int(e.nameOff), count: Int(e.nameLen))
    }

    @inline(__always) static func isWordStart(_ name: UnsafeBufferPointer<UInt8>,
                                              _ exact: UnsafeBufferPointer<UInt8>?, _ pos: Int) -> Bool {
        let prev = name[pos - 1], cur = name[pos]
        if !isWordByte(prev) { return true }
        // Japanese, Chinese and other text outside ASCII has no spaces between
        // words, so it counts as a word start anywhere.
        if prev >= 0x80 || cur >= 0x80 { return true }
        // Between letters and digits: "report2024", "IMG2024".
        if isDigit(prev) != isDigit(cur) { return true }
        // camelCase: "MyReport".
        if let x = exact, pos < x.count {
            let a = x[pos - 1], b = x[pos]
            if a >= 97 && a <= 122 && b >= 65 && b <= 90 { return true }
        }
        return false
    }

    @inline(__always) static func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }

    @inline(__always) static func isWordByte(_ b: UInt8) -> Bool {
        (b >= 97 && b <= 122) || (b >= 65 && b <= 90) || (b >= 48 && b <= 57) || b >= 0x80
    }

    @inline(__always)
    func test(_ a: CompiledQuery.Atom, _ i: Int, _ e: IndexEntry) -> Bool {
        switch a.op {
        case .name:
            let name = nameSlice(e)
            if a.wildcard { return Matcher.glob(a.pattern, name) }
            return wordStartsOnly ? containsAtWordStart(e, name, a.pattern) : Matcher.contains(name, a.pattern)
        case .path:
            let path = buildPath(i)
            return a.wildcard ? Matcher.glob(a.pattern, path) : Matcher.contains(path, a.pattern)
        case .ext:
            if e.isDirectory && e.flags & EntryFlags.package.rawValue == 0 { return false }
            let name = UnsafeBufferPointer(start: foldedBase + Int(e.foldOff), count: Int(e.foldLen))
            if let k = Matcher.extKey(name) { return Matcher.has(a.keys, k) }
            guard a.longExts.count > 0, let r = Matcher.extRange(name) else { return false }
            return Matcher.containsExt(a.longExts, UnsafeBufferPointer(rebasing: name[r]))
        case .kind:
            let isPackage = e.flags & EntryFlags.package.rawValue != 0
            switch a.kindCode {
            case .folder: return e.isDirectory && !isPackage
            case .file: return !e.isDirectory || isPackage
            case .app: if !isPackage { return false }
            case .byExtension: if e.isDirectory && !isPackage { return false }
            }
            let name = UnsafeBufferPointer(start: foldedBase + Int(e.foldOff), count: Int(e.foldLen))
            guard let k = Matcher.extKey(name) else { return false }
            return Matcher.has(a.keys, k)
        case .size:
            return !e.isDirectory && a.sizeRange.contains(e.sizeOrChildren)
        case .modified:
            return a.timeRange.contains(Int64(e.mtime))
        case .created:
            return a.timeRange.contains(Int64(e.ctime))
        case .regex:
            // Names are stored with a 0 byte after them, as C expects.
            guard regexOK[a.regexIndex] else { return false }
            let cname = UnsafeRawPointer(namesBase + Int(e.nameOff)).assumingMemoryBound(to: CChar.self)
            return regexec(regexes + a.regexIndex, cname, 0, nil, 0) == 0
        case .tag:
            guard let bits = tagBits, a.tagIndex >= 0 else { return false }
            return bits[a.tagIndex * tagWords + i >> 6] & (1 << UInt64(i & 63)) != 0
        }
    }

    @inline(__always) static func has(_ keys: UnsafeBufferPointer<UInt64>, _ k: UInt64) -> Bool {
        for x in keys where x == k { return true }
        return false
    }

    static func containsExt(_ list: UnsafeBufferPointer<UInt8>, _ ext: UnsafeBufferPointer<UInt8>) -> Bool {
        var start = 0
        for i in 0..<list.count where list[i] == 0 {
            if i - start == ext.count, memcmp(list.baseAddress! + start, ext.baseAddress!, ext.count) == 0 { return true }
            start = i + 1
        }
        return false
    }

    /// Writes the full path of entry `i` into the scratch buffer (folded or exact).
    @inline(__always) func buildPath(_ i: Int) -> UnsafeBufferPointer<UInt8> {
        var depth = 0
        var cur = Int32(i)
        while cur >= 0 && depth < chainCap {
            chain[depth] = cur
            depth += 1
            cur = entries[Int(cur)].parent
        }
        var len = 0
        var k = depth - 1
        while k >= 0 {
            let s = nameSlice(entries[Int(chain[k])])
            if k != depth - 1 && len > 0 && pathBuf[len - 1] != UInt8(ascii: "/") && len < pathCap {
                pathBuf[len] = UInt8(ascii: "/")
                len += 1
            }
            let n = min(s.count, pathCap - len)
            if n > 0 { memcpy(pathBuf + len, s.baseAddress!, n) }
            len += n
            k -= 1
        }
        return UnsafeBufferPointer(start: pathBuf, count: len)
    }

    @inline(__always) static func contains(_ hay: UnsafeBufferPointer<UInt8>, _ needle: UnsafeBufferPointer<UInt8>) -> Bool {
        guard needle.count <= hay.count else { return false }
        if needle.count == 0 { return true }
        return memmem(hay.baseAddress!, hay.count, needle.baseAddress!, needle.count) != nil
    }

    /// Wildcard match of the whole string: `*` any run, `?` one character.
    static func glob(_ p: UnsafeBufferPointer<UInt8>, _ s: UnsafeBufferPointer<UInt8>) -> Bool {
        let star = UInt8(ascii: "*"), q = UInt8(ascii: "?")
        var pi = 0, si = 0
        var starP = -1, starS = 0
        @inline(__always) func nextChar(_ i: Int) -> Int {
            var j = i + 1
            while j < s.count && s[j] & 0xC0 == 0x80 { j += 1 }
            return j
        }
        while si < s.count {
            if pi < p.count && p[pi] == q {
                pi += 1
                si = nextChar(si)
            } else if pi < p.count && p[pi] == star {
                starP = pi
                starS = si
                pi += 1
            } else if pi < p.count && p[pi] == s[si] {
                pi += 1
                si += 1
            } else if starP >= 0 {
                pi = starP + 1
                starS += 1
                si = starS
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == star { pi += 1 }
        return pi == p.count
    }
}
