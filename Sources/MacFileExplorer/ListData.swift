import AppKit
import ExplorerCore

/// What the file list shows: a sorted, grouped folder listing, index search
/// results, or Spotlight results. Rows are materialized lazily so millions of
/// search results cost almost nothing until they scroll into view.
@MainActor
final class ListData {
    enum Source {
        case folder([FileItem])
        case index(SearchResult)
        case urls([URL])
    }

    struct Section {
        let title: String
        let range: Range<Int>
        /// For search results grouped by folder: the folder, to open it.
        var path: String? = nil
    }

    let source: Source
    let sections: [Section]
    let count: Int
    let version: Int
    private var cache: [Int: FileItem] = [:]
    private var rowByURL: [URL: Int]?

    private static var nextVersion = 0

    init(source: Source, sections: [Section]? = nil) {
        self.source = source
        switch source {
        case let .folder(items): count = items.count
        case let .index(r): count = r.count
        case let .urls(u): count = u.count
        }
        self.sections = sections ?? [Section(title: "", range: 0..<count)]
        ListData.nextVersion += 1
        version = ListData.nextVersion
    }

    static let empty = ListData(source: .folder([]))

    var isSearch: Bool {
        if case .folder = source { return false }
        return true
    }

    var isGrouped: Bool { sections.count > 1 || !(sections.first?.title.isEmpty ?? true) }

    var searchResult: SearchResult? {
        if case let .index(r) = source { return r }
        return nil
    }

    func item(_ i: Int) -> FileItem {
        switch source {
        case let .folder(items):
            return items[i]
        case let .index(r):
            if let c = cache[i] { return c }
            if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
            let item = FileItem(entry: r.info(at: i))
            cache[i] = item
            return item
        case let .urls(urls):
            if let c = cache[i] { return c }
            if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
            let item = FileItem(url: urls[i])
            cache[i] = item
            return item
        }
    }

    func url(_ i: Int) -> URL {
        switch source {
        case let .folder(items): return items[i].url
        case let .index(r):
            // The item the row shows, not whatever its place in the index
            // holds by now.
            if let shown = cache[i] { return shown.url }
            let info = r.info(at: i)
            return URL(fileURLWithPath: info.path, isDirectory: info.isDirectory)
        case let .urls(urls): return urls[i]
        }
    }

    /// The rows' items, without results that have been deleted since.
    func urls(_ rows: IndexSet) -> [URL] {
        rows.filter { $0 < count }.map { url($0) }.filter { $0.path != FileIndex.gonePath }
    }

    func items(_ rows: IndexSet) -> [FileItem] { rows.filter { $0 < count }.map { item($0) } }

    func row(of url: URL) -> Int? {
        if rowByURL == nil {
            var map: [URL: Int] = [:]
            switch source {
            case let .folder(items):
                for (i, it) in items.enumerated() { map[it.url.standardizedFileURL] = i }
            case let .urls(urls):
                for (i, u) in urls.enumerated() { map[u.standardizedFileURL] = i }
            case .index:
                break  // too many rows to map
            }
            rowByURL = map
        }
        return rowByURL?[url.standardizedFileURL]
    }

    /// Total size of the selected rows. Uses the index directly for search
    /// results so selecting a million rows stays fast.
    func totalSize(_ rows: IndexSet) -> Int64 {
        switch source {
        case .index(let r):
            var total: UInt64 = 0
            for i in rows where i < r.count { total &+= r.index.info(r.items[i]).size }
            return Int64(clamping: total)
        default:
            return rows.reduce(Int64(0)) { $0 + (item($1).size ?? 0) }
        }
    }

    // MARK: - Folder listings

    static func folder(_ items: [FileItem], sort: SortKey, ascending: Bool, foldersFirst: Bool,
                       groupBy: GroupBy) -> ListData {
        var sorted = sortedItems(items, sort: sort, ascending: ascending, foldersFirst: foldersFirst)
        guard groupBy != .none else { return ListData(source: .folder(sorted)) }

        // Stable grouping: keep the sort order within each group.
        var groups: [String: (title: String, items: [FileItem])] = [:]
        for item in sorted {
            let g = group(item, by: groupBy)
            groups[g.order, default: (g.title, [])].items.append(item)
        }
        sorted = []
        var sections: [Section] = []
        for order in groups.keys.sorted() {
            let g = groups[order]!
            sections.append(Section(title: g.title, range: sorted.count..<(sorted.count + g.items.count)))
            sorted.append(contentsOf: g.items)
        }
        return ListData(source: .folder(sorted), sections: sections)
    }

    /// A folder's items in the list's order. Safe on any thread.
    nonisolated static func sortedItems(_ items: [FileItem], sort: SortKey, ascending: Bool, foldersFirst: Bool) -> [FileItem] {
        items.sorted { a, b in
            if foldersFirst && a.isFolder != b.isFolder { return a.isFolder }
            let r = compare(a, b, by: sort)
            if r == .orderedSame { return a.sortName.localizedStandardCompare(b.sortName) == .orderedAscending }
            return ascending ? r == .orderedAscending : r == .orderedDescending
        }
    }

    nonisolated static func compare(_ a: FileItem, _ b: FileItem, by key: SortKey) -> ComparisonResult {
        func cmp<T: Comparable>(_ x: T, _ y: T) -> ComparisonResult { x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame) }
        switch key {
        case .name, .relevance: return a.sortName.localizedStandardCompare(b.sortName)
        case .folder: return a.parent.path.localizedStandardCompare(b.parent.path)
        case .modified: return cmp(a.modified ?? .distantPast, b.modified ?? .distantPast)
        case .created: return cmp(a.created ?? .distantPast, b.created ?? .distantPast)
        case .size: return cmp(a.size ?? -1, b.size ?? -1)
        case .kind: return a.kind.localizedStandardCompare(b.kind)
        case .ext: return a.ext.localizedStandardCompare(b.ext)
        }
    }

    /// Windows-style group headers. `order` sorts the groups.
    static func group(_ item: FileItem, by key: GroupBy) -> (order: String, title: String) {
        let g = groupNumber(item, by: key)
        if key == .kind && !item.isFolder { return ("1" + item.kind.lowercased(), item.kind) }
        return (String(format: "%02d", g.order), g.title)
    }

    static func groupNumber(_ item: FileItem, by key: GroupBy) -> (order: Int, title: String) {
        switch key {
        case .none:
            return (0, "")
        case .name:
            guard let first = item.sortName.uppercased().unicodeScalars.first else { return (9, L("Other")) }
            switch first {
            case "0"..."9": return (0, "0 – 9")
            case "A"..."H": return (1, "A – H")
            case "I"..."P": return (2, "I – P")
            case "Q"..."Z": return (3, "Q – Z")
            default: return (4, L("Other"))
            }
        case .kind:
            return item.isFolder ? (0, L("Folder")) : (1, item.kind)
        case .modified:
            guard let d = item.modified else { return (99, L("Unknown")) }
            let cal = Calendar.current
            let now = Date()
            if d > now.addingTimeInterval(60) { return (0, L("In the future")) }
            if cal.isDateInToday(d) { return (1, L("Today")) }
            if cal.isDateInYesterday(d) { return (2, L("Yesterday")) }
            if cal.isDate(d, equalTo: now, toGranularity: .weekOfYear) { return (3, L("Earlier this week")) }
            if let lastWeek = cal.date(byAdding: .weekOfYear, value: -1, to: now),
               cal.isDate(d, equalTo: lastWeek, toGranularity: .weekOfYear) { return (4, L("Last week")) }
            if cal.isDate(d, equalTo: now, toGranularity: .month) { return (5, L("Earlier this month")) }
            if let lastMonth = cal.date(byAdding: .month, value: -1, to: now),
               cal.isDate(d, equalTo: lastMonth, toGranularity: .month) { return (6, L("Last month")) }
            if cal.isDate(d, equalTo: now, toGranularity: .year) { return (7, L("Earlier this year")) }
            return (8, L("A long time ago"))
        case .size:
            guard let s = item.size else { return (0, L("Folders")) }
            let kb: Int64 = 1024, mb = kb * 1024, gb = mb * 1024
            switch s {
            case 0: return (1, L("Empty"))
            case ..<(16 * kb): return (2, L("Tiny (0 – 16 KB)"))
            case ..<mb: return (3, L("Small (16 KB – 1 MB)"))
            case ..<(128 * mb): return (4, L("Medium (1 – 128 MB)"))
            case ..<gb: return (5, L("Large (128 MB – 1 GB)"))
            case ..<(4 * gb): return (6, L("Huge (1 – 4 GB)"))
            default: return (7, L("Gigantic (> 4 GB)"))
            }
        }
    }
}
