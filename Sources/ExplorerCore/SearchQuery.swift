import Foundation

/// File kinds for `kind:` filters.
public enum KindFilter: String, CaseIterable, Sendable {
    case folder, file, image, video, audio, document, archive, app, code, pdf, text

    static let synonyms: [String: KindFilter] = [
        "folder": .folder, "folders": .folder, "dir": .folder, "directory": .folder,
        "file": .file, "files": .file,
        "image": .image, "images": .image, "picture": .image, "pictures": .image, "photo": .image, "photos": .image,
        "video": .video, "videos": .video, "movie": .video, "movies": .video,
        "audio": .audio, "music": .audio, "sound": .audio, "song": .audio, "songs": .audio,
        "document": .document, "documents": .document, "doc": .document, "docs": .document,
        "archive": .archive, "archives": .archive, "compressed": .archive, "zip": .archive,
        "app": .app, "apps": .app, "application": .app, "applications": .app, "program": .app, "programs": .app,
        "code": .code, "source": .code,
        "pdf": .pdf,
        "text": .text, "txt": .text,
    ]

    public static func from(_ word: String) -> KindFilter? { synonyms[word.lowercased()] }

    public var extensions: [String] {
        switch self {
        case .folder, .file: return []
        case .image: return ["jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "raw", "cr2",
                             "cr3", "nef", "arw", "dng", "svg", "ico", "icns", "psd", "avif", "jxl"]
        case .video: return ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "flv", "webm", "mpg", "mpeg", "3gp", "mts", "m2ts"]
        case .audio: return ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "alac", "ogg", "opus", "wma", "caf", "mid", "midi"]
        case .document: return ["pdf", "doc", "docx", "txt", "rtf", "rtfd", "pages", "numbers", "key", "xls", "xlsx",
                                "csv", "ppt", "pptx", "odt", "ods", "odp", "md", "epub", "tex", "vsdx", "one"]
        case .archive: return ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "dmg", "iso", "cab", "lz", "lzma"]
        case .app: return ["app"]
        case .code: return ["swift", "py", "js", "ts", "tsx", "jsx", "c", "h", "m", "mm", "cpp", "hpp", "cc", "java",
                            "kt", "go", "rs", "rb", "php", "cs", "sh", "zsh", "bash", "json", "yaml", "yml", "toml",
                            "xml", "html", "css", "scss", "sql", "r", "ipynb", "lua", "pl", "scala", "dart", "vue"]
        case .pdf: return ["pdf"]
        case .text: return ["txt", "md", "markdown", "log", "text", "rtf", "csv", "tsv"]
        }
    }
}

/// Something the parser couldn't use. The app words it in its language.
public enum SearchWarning: Sendable, Hashable {
    case extNeedsValue
    case unknownKind(String)
    case badSize(String)
    case badDate(String)
    case regexNeedsPattern
    case badPattern(String, reason: String)
    case tooComplex
    case folderNotIndexed(String)
    case tagNeedsName
    case tagsIncomplete

    /// In English, for the command-line tool and tests.
    public var english: String {
        switch self {
        case .extNeedsValue: return "ext: needs a value"
        case let .unknownKind(v): return "Unknown kind \"\(v)\""
        case let .badSize(v): return "Can't read size \"\(v)\""
        case let .badDate(v): return "Can't read date \"\(v)\""
        case .regexNeedsPattern: return "regex: needs a pattern"
        case let .badPattern(v, reason): return "Can't read pattern \"\(v)\": \(reason)"
        case .tooComplex: return "This search is too complex, so part of it was left out."
        case let .folderNotIndexed(path): return "The folder \(path) is not in the index."
        case .tagNeedsName: return "tag: needs a tag name"
        case .tagsIncomplete: return "Spotlight didn't list every tagged item, so tag: results may be incomplete."
        }
    }
}

/// A parsed search query: AND of groups, each group an OR of atoms.
public struct SearchQuery: Sendable {
    public enum Field: Sendable { case name, path }

    public enum Test: Sendable {
        /// `folded` is the folded pattern, `exact` the original (for Match case).
        case text(folded: [UInt8], exact: [UInt8], wildcard: Bool, field: Field)
        case ext([[UInt8]])
        case kind(KindFilter)
        case size(ClosedRange<UInt64>)
        case modified(ClosedRange<Int64>)
        case created(ClosedRange<Int64>)
        /// A regular expression matched against the name.
        case regex(String)
        /// A Finder tag, folded; `*` and `?` are wildcards.
        case tag(String)
    }

    public struct Atom: Sendable {
        public var test: Test
        public var negated: Bool
    }

    public var groups: [[Atom]] = []
    /// From `in:` — limit to this folder.
    public var scopePath: String?
    /// Things the parser didn't understand, for the status bar.
    public var warnings: [SearchWarning] = []

    public var isEmpty: Bool { groups.isEmpty && scopePath == nil }

    /// The tags the query asks about (folded), each once, to look up in
    /// Spotlight before it runs.
    public var tagPatterns: [String] {
        var out: [String] = []
        for g in groups {
            for a in g {
                if case let .tag(p) = a.test, !out.contains(p) { out.append(p) }
            }
        }
        return out
    }

    /// The words a result's name was matched on, as typed, for highlighting.
    /// Excluded words and filters aren't included; wildcards split a word into
    /// its literal parts ("IMG_*.jpg" gives "IMG_" and ".jpg").
    public var highlightTerms: [String] {
        var out: [String] = []
        for group in groups {
            for atom in group where !atom.negated {
                guard case let .text(_, exact, wildcard, field) = atom.test, field == .name else { continue }
                let text = String(decoding: exact, as: UTF8.self)
                let parts = wildcard ? text.split(whereSeparator: { $0 == "*" || $0 == "?" }).map(String.init) : [text]
                for p in parts where !p.isEmpty && !out.contains(p) { out.append(p) }
            }
        }
        return out
    }

    public init() {}

    // MARK: - Parsing

    struct Token {
        enum Mark { case none, open, close, negate }
        var text: String
        var quoted: Bool
        var mark: Mark = .none
        /// A filter whose value was in quotes, as in tag:"Q1, 2024".
        var quotedValue = false
    }

    /// A filter value in quotes that's read back exactly as it is.
    public static func quoted(_ value: String) -> String {
        var out = "", slashes = 0
        for c in value {
            if c == "\"" { out += String(repeating: "\\", count: slashes + 1) }
            slashes = c == "\\" ? slashes + 1 : 0
            out.append(c)
        }
        return "\"" + out + String(repeating: "\\", count: slashes) + "\""
    }

    static func tokenize(_ s: String) -> [Token] {
        var tokens: [Token] = []
        var cur = ""
        var quoted = false
        var inQuote = false
        var valueQuote = false
        var hadValueQuote = false
        var depth = 0
        func flush() {
            if !cur.isEmpty || quoted { tokens.append(Token(text: cur, quoted: quoted, quotedValue: hadValueQuote)) }
            cur = ""
            quoted = false
            hadValueQuote = false
        }
        let chars = Array(s)
        for (at, ch) in chars.enumerated() {
            if ch == "\"" || ch == "\u{201C}" || ch == "\u{201D}" {
                // Quotes after a filter's colon hold its value, as in
                // in:"~/Work Files"; elsewhere they make an exact phrase.
                if valueQuote {
                    // \" inside a quoted value is a quote mark in it:
                    // tag:"Say \"hi\"".
                    // Backslashes before it count in pairs, so one that
                    // belongs to the value is written \\.
                    let slashes = cur.reversed().prefix { $0 == "\\" }.count
                    if ch == "\"" && slashes > 0 {
                        let mark = slashes % 2 == 1 && chars[(at + 1)...].contains("\"")
                        if mark || slashes % 2 == 0 { cur.removeLast(slashes - slashes / 2) }
                        if mark {
                            cur.append("\"")
                            continue
                        }
                    }
                    inQuote = false
                    valueQuote = false
                    continue
                }
                if !inQuote && cur.contains(":") && !quoted {
                    inQuote = true
                    valueQuote = true
                    hadValueQuote = true
                    continue
                }
                inQuote.toggle()
                quoted = true
                continue
            }
            if !inQuote && ch.isWhitespace { flush(); continue }
            if !inQuote && ch == "(" && !quoted && (cur.isEmpty || cur == "-" || cur == "!") {
                if !cur.isEmpty { tokens.append(Token(text: cur, quoted: false, mark: .negate)) }
                cur = ""
                tokens.append(Token(text: "(", quoted: false, mark: .open))
                depth += 1
                continue
            }
            if !inQuote && ch == ")" && depth > 0 {
                flush()
                tokens.append(Token(text: ")", quoted: false, mark: .close))
                depth -= 1
                continue
            }
            if !inQuote && ch == "|" && !cur.contains(":") {
                flush()
                tokens.append(Token(text: "|", quoted: false))
                continue
            }
            cur.append(ch)
        }
        flush()
        return tokens.filter { !$0.text.isEmpty }
    }

    /// A parsed search before it's flattened: leaves are already AND-of-OR
    /// lists of atoms.
    private indirect enum Node {
        case leaf([[Atom]])
        case all([Node])
        case any([Node])
        case not(Node)
    }

    /// The most AND groups a search may expand to. Parentheses and OR can
    /// multiply them; past this, the rest is left out with a warning.
    static let maxGroups = 64

    /// Longer searches are cut to this many characters, so a huge paste
    /// can't make parsing or matching slow.
    public static let maxLength = 2000

    public static func parse(_ rawText: String, now: Date = Date(), calendar: Calendar = .current) -> SearchQuery {
        let text = rawText.count > maxLength ? String(rawText.prefix(maxLength)) : rawText
        var q = SearchQuery()
        let tokens = tokenize(text)
        var pos = 0

        func isWord(_ t: Token, _ words: Set<String>) -> Bool {
            t.mark == .none && !t.quoted && words.contains(t.text)
        }
        let orWords: Set<String> = ["|", "OR"], andWords: Set<String> = ["AND", "&"], notWords: Set<String> = ["NOT"]

        // Words side by side are AND; OR binds tighter: "a b | c" is a AND (b OR c).
        func parseAll() -> Node {
            var parts: [Node] = []
            while pos < tokens.count, tokens[pos].mark != .close {
                if isWord(tokens[pos], andWords) || isWord(tokens[pos], orWords) { pos += 1; continue }
                if let n = parseAny() { parts.append(n) }
            }
            return .all(parts)
        }
        func parseAny() -> Node? {
            var parts: [Node] = []
            if let first = parseUnary() { parts.append(first) }
            while pos < tokens.count, isWord(tokens[pos], orWords) {
                pos += 1
                if let next = parseUnary() { parts.append(next) }
            }
            if parts.isEmpty { return nil }
            return parts.count == 1 ? parts[0] : .any(parts)
        }
        func parseUnary() -> Node? {
            guard pos < tokens.count else { return nil }
            let t = tokens[pos]
            if t.mark == .close { return nil }
            if t.mark == .negate || isWord(t, notWords) {
                pos += 1
                // NOT before a single word negates that word, as before;
                // before a group it negates the whole group.
                if pos < tokens.count, tokens[pos].mark == .none, !isWord(tokens[pos], orWords.union(andWords).union(notWords)) {
                    let w = tokens[pos]
                    pos += 1
                    return leaf(w, negated: true, into: &q, now: now, calendar: calendar).map { .leaf($0) }
                }
                return parseUnary().map { .not($0) }
            }
            if t.mark == .open {
                pos += 1
                let inner = parseAll()
                if pos < tokens.count, tokens[pos].mark == .close { pos += 1 }
                return inner
            }
            if isWord(t, orWords) || isWord(t, andWords) { pos += 1; return nil }
            pos += 1
            return leaf(t, negated: false, into: &q, now: now, calendar: calendar).map { .leaf($0) }
        }

        var tree: [Node] = []
        while pos < tokens.count {
            tree.append(parseAll())
            if pos < tokens.count { pos += 1 }  // a stray ")"
        }
        var truncated = false
        q.groups = flatten(.all(tree), truncated: &truncated).filter { !$0.isEmpty }
        if truncated { q.warnings.append(.tooComplex) }
        return q
    }

    /// Turns the tree into AND-of-OR groups, which the engine runs.
    private static func flatten(_ node: Node, truncated: inout Bool) -> [[Atom]] {
        func product(_ a: [[Atom]], _ b: [[Atom]]) -> [[Atom]] {
            // An empty list means "no condition", which absorbs an OR.
            if a.isEmpty || b.isEmpty { return [] }
            var out: [[Atom]] = []
            for x in a {
                for y in b {
                    if out.count >= maxGroups { truncated = true; return out }
                    out.append(x + y)
                }
            }
            return out
        }
        func negate(_ a: Atom) -> Atom { var n = a; n.negated.toggle(); return n }
        switch node {
        case let .leaf(groups):
            return groups
        case let .all(parts):
            var out: [[Atom]] = []
            for p in parts { out += flatten(p, truncated: &truncated) }
            if out.count > maxGroups { truncated = true; out = Array(out.prefix(maxGroups)) }
            return out
        case let .any(parts):
            var acc: [[Atom]]?
            for p in parts {
                let f = flatten(p, truncated: &truncated)
                acc = acc.map { product($0, f) } ?? f
            }
            return acc ?? []
        case let .not(inner):
            // NOT (A AND B) is (NOT A) OR (NOT B); NOT (x OR y) is NOT x AND NOT y.
            let groups = flatten(inner, truncated: &truncated)
            var acc: [[Atom]]?
            for g in groups {
                let negated = g.map { [negate($0)] }
                acc = acc.map { product($0, negated) } ?? negated
            }
            return acc ?? []
        }
    }

    /// The conditions for one word or filter, as AND-of-OR groups. Nil when
    /// it adds none (in:, or a filter it couldn't read).
    private static func leaf(_ token: Token, negated: Bool, into q: inout SearchQuery,
                             now: Date, calendar: Calendar) -> [[Atom]]? {
        var t = token.text
        var negated = negated
        if !token.quoted, t.count > 1, t.first == "-" || t.first == "!" {
            negated.toggle()
            t.removeFirst()
        }
        guard !token.quoted, let colon = t.firstIndex(of: ":"), colon != t.startIndex else {
            return [[textAtom(t, negated: negated)]]
        }
        let key = t[..<colon].lowercased()
        var value = String(t[t.index(after: colon)...])
        let quotedValue = token.quotedValue || value.hasPrefix("\"")
        // Quotes the tokenizer already took off are gone; a quote mark left
        // in a value it read that way belongs to the value.
        if !token.quotedValue {
            if value.hasPrefix("\"") { value.removeFirst() }
            if value.hasSuffix("\"") { value.removeLast() }
        }
        switch key {
        case "ext", "extension":
            let exts = value.split(whereSeparator: { ";,|".contains($0) }).map { part -> [UInt8] in
                var e = String(part)
                if e.hasPrefix("*.") { e.removeFirst(2) } else if e.hasPrefix(".") { e.removeFirst() }
                return NameFolding.fold(e)
            }.filter { !$0.isEmpty }
            if exts.isEmpty { q.warnings.append(.extNeedsValue); return nil }
            return [[Atom(test: .ext(exts), negated: negated)]]
        case "kind", "type":
            let kinds = value.split(whereSeparator: { ";,|".contains($0) }).compactMap { KindFilter.from(String($0)) }
            if kinds.isEmpty { q.warnings.append(.unknownKind(value)); return nil }
            // Several kinds in one filter mean any of them; leaving them out
            // means none of them.
            let atoms = kinds.map { Atom(test: .kind($0), negated: negated) }
            return negated ? atoms.map { [$0] } : [atoms]
        case "size":
            guard let r = parseSize(value) else { q.warnings.append(.badSize(value)); return nil }
            return [[Atom(test: .size(r), negated: negated)]]
        case "dm", "datemodified", "modified", "date":
            guard let r = parseDate(value, now: now, calendar: calendar) else {
                q.warnings.append(.badDate(value)); return nil
            }
            return [[Atom(test: .modified(r), negated: negated)]]
        case "dc", "datecreated", "created":
            guard let r = parseDate(value, now: now, calendar: calendar) else {
                q.warnings.append(.badDate(value)); return nil
            }
            return [[Atom(test: .created(r), negated: negated)]]
        case "regex", "re":
            guard !value.isEmpty else { q.warnings.append(.regexNeedsPattern); return nil }
            if let problem = RegexCheck.problem(value) {
                q.warnings.append(.badPattern(value, reason: problem))
                return nil
            }
            return [[Atom(test: .regex(value), negated: negated)]]
        case "tag", "tags":
            // A quoted name is one name, taken as it is: tag:"Q1, 2024".
            let names = quotedValue
                ? [FinderTags.literal(FinderTags.fold(value.trimmingCharacters(in: .whitespaces)))].filter { !$0.isEmpty }
                : value.split(whereSeparator: { ";,|".contains($0) })
                    .map { FinderTags.fold($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
            if names.isEmpty { q.warnings.append(.tagNeedsName); return nil }
            // As with kind:, several tags in one filter mean any of them.
            let atoms = names.map { Atom(test: .tag($0), negated: negated) }
            return negated ? atoms.map { [$0] } : [atoms]
        case "folder", "folders":
            var out: [[Atom]] = [[Atom(test: .kind(.folder), negated: false)]]
            if !value.isEmpty { out.append([textAtom(value, negated: negated)]) }
            return out
        case "file", "files":
            var out: [[Atom]] = [[Atom(test: .kind(.file), negated: false)]]
            if !value.isEmpty { out.append([textAtom(value, negated: negated)]) }
            return out
        case "name":
            return value.isEmpty ? nil : [[textAtom(value, negated: negated, field: .name)]]
        case "path":
            return value.isEmpty ? nil : [[textAtom(value, negated: negated, field: .path)]]
        case "in", "infolder", "scope", "parent":
            if !value.isEmpty { q.scopePath = expandPath(value) }
            return nil
        default:
            return [[textAtom(t, negated: negated)]]
        }
    }

    static func textAtom(_ s: String, negated: Bool, field: Field? = nil) -> Atom {
        let wildcard = s.contains("*") || s.contains("?")
        let f = field ?? (s.contains("/") ? .path : .name)
        return Atom(test: .text(folded: NameFolding.fold(s), exact: NameFolding.exactBytes(s), wildcard: wildcard, field: f),
                    negated: negated)
    }

    public static func expandPath(_ s: String) -> String {
        var p = s
        if p == "~" || p.hasPrefix("~/") {
            p = NSHomeDirectory() + p.dropFirst()
        }
        return p
    }

    // MARK: Size

    static let kb: UInt64 = 1024
    static let mb: UInt64 = 1024 * 1024
    static let gb: UInt64 = 1024 * 1024 * 1024

    /// Windows size words.
    static let sizeWords: [String: ClosedRange<UInt64>] = [
        "empty": 0...0,
        "tiny": 1...(10 * kb),
        "small": (10 * kb + 1)...(100 * kb),
        "medium": (100 * kb + 1)...mb,
        "large": (mb + 1)...(16 * mb),
        "huge": (16 * mb + 1)...(128 * mb),
        "gigantic": (128 * mb + 1)...UInt64.max,
    ]

    static func parseBytes(_ s: String) -> UInt64? {
        let lower = s.lowercased().trimmingCharacters(in: .whitespaces)
        var numberPart = ""
        var unitPart = ""
        for ch in lower {
            if unitPart.isEmpty && (ch.isNumber || ch == ".") { numberPart.append(ch) } else { unitPart.append(ch) }
        }
        guard let n = Double(numberPart), n.isFinite, n >= 0 else { return nil }
        let mult: Double
        switch unitPart {
        case "", "b", "byte", "bytes": mult = 1
        case "k", "kb", "kib": mult = 1024
        case "m", "mb", "mib": mult = 1024 * 1024
        case "g", "gb", "gib": mult = 1024 * 1024 * 1024
        case "t", "tb", "tib": mult = 1024 * 1024 * 1024 * 1024
        default: return nil
        }
        // Clamp instead of trapping on sizes past what 64 bits can hold.
        let bytes = n * mult
        return bytes >= 18_446_744_073_709_551_616.0 ? UInt64.max : UInt64(bytes)
    }

    static func parseSize(_ value: String) -> ClosedRange<UInt64>? {
        let v = value.lowercased()
        if let r = sizeWords[v] { return r }
        if let range = v.range(of: "..") {
            guard let a = parseBytes(String(v[..<range.lowerBound])), let b = parseBytes(String(v[range.upperBound...])), a <= b
            else { return nil }
            return a...b
        }
        for op in [">=", "<=", ">", "<", "="] where v.hasPrefix(op) {
            guard let n = parseBytes(String(v.dropFirst(op.count))) else { return nil }
            switch op {
            case ">=": return n...UInt64.max
            case "<=": return 0...n
            case ">": return (n == UInt64.max ? n : n + 1)...UInt64.max
            case "<": return 0...(n == 0 ? 0 : n - 1)
            default: return n...n
            }
        }
        guard let n = parseBytes(v) else { return nil }
        return n...UInt64.max
    }

    // MARK: Dates

    /// Turns a date word or literal into a range of seconds since 1970.
    static func parseDate(_ value: String, now: Date, calendar: Calendar) -> ClosedRange<Int64>? {
        let v = value.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "")
        if let range = v.range(of: "..") {
            guard let a = dateInterval(String(v[..<range.lowerBound]), now: now, calendar: calendar),
                  let b = dateInterval(String(v[range.upperBound...]), now: now, calendar: calendar) else { return nil }
            // Either order works ("dm:2025..2024"), and so does a half-typed
            // range such as "dm:2024..2".
            let lo = min(secs(a.start), secs(b.start)), hi = max(secs(a.end), secs(b.end)) - 1
            return lo <= hi ? lo...hi : nil
        }
        for op in [">=", "<=", ">", "<"] where v.hasPrefix(op) {
            guard let d = dateInterval(String(v.dropFirst(op.count)), now: now, calendar: calendar) else { return nil }
            switch op {
            case ">=": return secs(d.start)...Int64.max
            case "<=": return Int64.min...(secs(d.end) - 1)
            case ">": return secs(d.end)...Int64.max
            default: return Int64.min...(secs(d.start) - 1)
            }
        }
        guard let d = dateInterval(v, now: now, calendar: calendar) else { return nil }
        return secs(d.start)...(secs(d.end) - 1)
    }

    /// Seconds since 1970, clamped well inside Int64 so later ±1 can't overflow.
    static func secs(_ d: Date) -> Int64 {
        let t = d.timeIntervalSince1970.rounded(.down)
        guard t.isFinite else { return 0 }
        return Int64(max(-4.0e18, min(4.0e18, t)))
    }

    static func dateInterval(_ v: String, now: Date, calendar cal: Calendar) -> DateInterval? {
        func interval(_ unit: Calendar.Component, offset: Int) -> DateInterval? {
            guard let shifted = cal.date(byAdding: unit, value: offset, to: now) else { return nil }
            return cal.dateInterval(of: unit, for: shifted)
        }
        switch v {
        case "today": return interval(.day, offset: 0)
        case "yesterday": return interval(.day, offset: -1)
        case "thisweek": return interval(.weekOfYear, offset: 0)
        case "lastweek": return interval(.weekOfYear, offset: -1)
        case "thismonth": return interval(.month, offset: 0)
        case "lastmonth": return interval(.month, offset: -1)
        case "thisyear": return interval(.year, offset: 0)
        case "lastyear": return interval(.year, offset: -1)
        default: break
        }
        // Relative: 7d, 24h, 2w, 3m (months), 1y — "within the last …".
        if let last = v.last, "hdwmy".contains(last), let n = Int(v.dropLast()), n > 0 {
            let unit: Calendar.Component = ["h": .hour, "d": .day, "w": .weekOfYear, "m": .month, "y": .year][String(last)]!
            guard let start = cal.date(byAdding: unit, value: -n, to: now) else { return nil }
            return DateInterval(start: start, end: now.addingTimeInterval(1))
        }
        // Literal dates.
        let formats: [(String, Calendar.Component)] = [
            ("yyyy-MM-dd", .day), ("yyyy/MM/dd", .day), ("M/d/yyyy", .day), ("d.M.yyyy", .day),
            ("yyyy-MM", .month), ("yyyy", .year),
        ]
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        for (format, unit) in formats {
            f.dateFormat = format
            if let d = f.date(from: v), f.string(from: d).count == v.count || unit != .day {
                return cal.dateInterval(of: unit, for: d)
            }
        }
        return nil
    }
}
