import CoreServices
import Foundation
import os

/// A Finder tag: a name and one of Finder's seven colors (or none).
public struct FinderTag: Hashable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    /// Finder's color number: 0 none, 1 gray, 2 green, 3 purple, 4 blue,
    /// 5 yellow, 6 red, 7 orange.
    public let color: Int

    public init(name: String, color: Int) {
        self.name = name
        self.color = (0...7).contains(color) ? color : 0
    }
}

/// Reads and writes Finder tags on files, and finds tagged files through
/// Spotlight. The index doesn't keep tags: reading them for every file on the
/// Mac would slow every scan, and Spotlight already keeps a list.
public enum FinderTags {
    /// Where macOS keeps a file's tags: a list of "name" or "name\ncolor".
    public static let attribute = "com.apple.metadata:_kMDItemUserTags"

    /// The tags on the item itself (a link's own tags, not its target's).
    /// Empty when it has none or can't be read.
    public static func read(path: String) -> [FinderTag] {
        let size = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        // Real tag lists are small; a huge one is not worth reading for a row.
        guard size > 0, size < 64 * 1024 else { return [] }
        var data = Data(count: size)
        let got = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        guard got > 0 else { return [] }
        return parse(data.prefix(got))
    }

    /// The tags on the item, for changing them. Throws if there are some
    /// that can't be read, so they aren't replaced by a list without them.
    public static func readToEdit(path: String) throws -> [FinderTag] {
        let size = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        if size < 0 {
            if errno == ENOATTR { return [] }
            throw posixError(path)
        }
        let tags = read(path: path)
        if tags.isEmpty && size > 60 { throw POSIXError(.EILSEQ, userInfo: [NSFilePathErrorKey: path]) }
        return tags
    }

    /// The tags in the attribute's property list. Anything else gives none.
    public static func parse(_ data: Data) -> [FinderTag] {
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any] else { return [] }
        var out: [FinderTag] = []
        for case let s as String in list {
            let parts = s.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            guard !name.isEmpty, !out.contains(where: { $0.name == name }) else { continue }
            let color = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            out.append(FinderTag(name: name, color: color))
        }
        return out
    }

    /// A tag name as it can be stored: one line (a line break separates the
    /// name from its color), no spaces around it.
    public static func clean(_ name: String) -> String {
        name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Replaces the item's tags, with their colors. It writes the item
    /// itself, never what a symbolic link points to, as Finder does. Names
    /// are cleaned, and a name that's there twice is kept once.
    public static func write(_ tags: [FinderTag], path: String) throws {
        var seen = Set<String>()
        var list: [String] = []
        for t in tags {
            let name = clean(t.name)
            guard !name.isEmpty, seen.insert(fold(name)).inserted else { continue }
            list.append("\(name)\n\(t.color)")
        }
        defer { lookupCache.withLock { $0 = [:] } }
        if list.isEmpty {
            if removexattr(path, attribute, XATTR_NOFOLLOW) != 0 && errno != ENOATTR { throw posixError(path) }
            return
        }
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
        let rc = data.withUnsafeBytes { setxattr(path, attribute, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
        if rc != 0 { throw posixError(path) }
    }

    private static func posixError(_ path: String) -> Error {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: [NSFilePathErrorKey: path])
    }

    // MARK: - Spotlight

    /// Folds a tag name for comparing: case, accents and width ignored.
    public static func fold(_ s: String) -> String { NameFolding.foldString(s) }

    /// Whether a tag name matches what was typed after `tag:` (already
    /// folded). `*` is any text and `?` one character; a backslash makes the
    /// next character plain, as for a quoted name.
    public static func matches(_ pattern: String, _ name: String) -> Bool {
        glob(Array(pattern), Array(fold(name)))
    }

    /// A pattern that matches this name and nothing else, for `tag:"…"`.
    public static func literal(_ folded: String) -> String {
        var out = ""
        for c in folded {
            if c == "*" || c == "?" || c == "\\" { out.append("\\") }
            out.append(c)
        }
        return out
    }

    private static func glob(_ p: [Character], _ s: [Character]) -> Bool {
        var pi = 0, si = 0, star = -1, mark = 0
        while si < s.count {
            if pi < p.count, p[pi] == "\\", pi + 1 < p.count, p[pi + 1] == s[si] {
                pi += 2; si += 1
            } else if pi < p.count, p[pi] != "\\", p[pi] != "*", p[pi] == "?" || p[pi] == s[si] {
                pi += 1; si += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi; mark = si; pi += 1
            } else if star >= 0 {
                pi = star + 1; mark += 1; si = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    /// What Spotlight is asked for a pattern: `*` for any wildcard (it reads
    /// `?` as a plain question mark), so it finds at least every match, and
    /// `matches` then keeps the right ones.
    static func spotlightPattern(_ pattern: String) -> String {
        var out = ""
        var escaped = false
        for c in pattern {
            if escaped { out.append(c == "*" || c == "?" ? "*" : c); escaped = false; continue }
            switch c {
            case "\\": escaped = true
            case "?": out.append("*")
            default: out.append(c)
            }
        }
        return out
    }

    /// The most tagged items one search reads from Spotlight.
    public static let lookupLimit = 50_000

    /// Spotlight's answer for some tags: the paths with each pattern, and
    /// whether that's all of them (false if Spotlight failed or there were
    /// more than `lookupLimit`).
    public struct Lookup: Sendable {
        public var paths: [String: [String]]
        public var complete: Bool
    }

    /// Recent answers, so a search left on screen that re-runs as files
    /// change doesn't ask Spotlight each time. Writing tags clears it.
    private static let lookupCache = OSAllocatedUnfairLock<[String: (Date, Lookup)]>(initialState: [:])

    /// The paths of the items whose tags match each pattern (folded, as
    /// `SearchQuery.tagPatterns` has them), from Spotlight. Items Spotlight
    /// doesn't index, such as on drives it's turned off for, aren't found.
    public static func paths(matching patterns: [String], scope: String? = nil,
                             cancel: CancellationFlag? = nil) -> Lookup {
        var out: [String: [String]] = [:]
        for p in patterns { out[p] = [] }
        guard !patterns.isEmpty else { return Lookup(paths: out, complete: true) }
        let cacheKey = patterns.joined(separator: "\u{0}") + "\u{1}" + (scope ?? "")
        if let (at, hit) = lookupCache.withLock({ $0[cacheKey] }), Date().timeIntervalSince(at) < 5 { return hit }
        let terms = patterns.map { "kMDItemUserTags == \"\(escape(spotlightPattern($0)))\"cd" }
        var count = 0
        let ok = forEachTagged(query: terms.joined(separator: " || "), scope: scope, limit: lookupLimit, cancel: cancel) { path, names in
            count += 1
            for p in patterns where names.contains(where: { matches(p, $0) }) { out[p]?.append(path) }
        }
        let result = Lookup(paths: out, complete: ok && count < lookupLimit)
        // A cancelled or cut-short answer isn't worth keeping.
        guard ok else { return result }
        lookupCache.withLock { cache in
            if cache.count > 32 { cache.removeAll() }
            cache[cacheKey] = (Date(), result)
        }
        return result
    }

    /// Every tag on the Mac that Spotlight knows, with one item that has it
    /// (to read its color from).
    public static func allInUse(limit: Int = 20_000) -> [(name: String, example: String)] {
        var out: [(name: String, example: String)] = []
        var seen = Set<String>()
        _ = forEachTagged(query: "kMDItemUserTags == \"*\"", scope: nil, limit: limit, cancel: nil) { path, names in
            for n in names where seen.insert(fold(n)).inserted { out.append((n, path)) }
        }
        return out
    }

    /// Spotlight's query language puts text in double quotes, with a
    /// backslash before a quote or backslash. `*` and `?` stay wildcards.
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// How long a tag search waits for Spotlight.
    public static let lookupTimeout: TimeInterval = 10

    /// False if Spotlight couldn't run the query, or it was cancelled or
    /// took longer than `lookupTimeout` (what came in by then is still read).
    private static func forEachTagged(query text: String, scope: String?, limit: Int, cancel: CancellationFlag?,
                                      _ body: (String, [String]) -> Void) -> Bool {
        // Asking for the tags up front is about 80 times faster than one by one.
        let tagsKey = "kMDItemUserTags" as CFString
        guard let query = MDQueryCreate(kCFAllocatorDefault, text as CFString, [tagsKey] as CFArray, nil) else { return false }
        let scopes: [Any] = scope.map { [$0] } ?? [kMDQueryScopeComputer as Any]
        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        MDQuerySetMaxCount(query, limit)
        // Spotlight answers on this thread's run loop, which runs here in
        // short turns, so a newer search or the time limit can stop it.
        guard MDQueryExecute(query, 0) else { return false }
        defer { MDQueryStop(query) }
        let deadline = Date().addingTimeInterval(lookupTimeout)
        var finished = MDQueryIsGatheringComplete(query)
        while !finished {
            if cancel?.isCancelled == true || Date() > deadline { break }
            CFRunLoopRunInMode(.defaultMode, 0.05, false)
            finished = MDQueryIsGatheringComplete(query)
        }
        MDQueryDisableUpdates(query)
        for i in 0..<MDQueryGetResultCount(query) {
            if i % 128 == 0, cancel?.isCancelled == true || Date() > deadline { return false }
            guard let raw = MDQueryGetResultAtIndex(query, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                  let value = MDQueryGetAttributeValueOfResultAtIndex(query, tagsKey, i),
                  let names = Unmanaged<CFTypeRef>.fromOpaque(value).takeUnretainedValue() as? [String] else { continue }
            body(path, names)
        }
        return finished
    }
}
