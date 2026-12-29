import Foundation

/// Matching and ranking for the jump-to-folder finder. Kept apart from the
/// window so it can be tested.
public enum Palette {
    /// Text as the finder compares it: case, accents and full-width letters
    /// ignored, so "resume" finds "Résumé" and "ｆｏｏ" finds "foo".
    public static func fold(_ s: String) -> String { NameFolding.foldString(s) }

    /// The words typed, folded. Quotes are dropped.
    public static func words(_ query: String) -> [String] {
        fold(query).replacingOccurrences(of: "\"", with: " ")
            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// How well the words match a command or place. Every word has to appear
    /// in the title or the context (for a command, the menu it's in). Higher
    /// is better; nil means no match.
    ///
    /// Best first: the title starts with what was typed; every word starts a
    /// word in the title; every word is in the title; some only in the
    /// context. Shorter titles win ties.
    public static func score(_ words: [String], title: String, context: String = "") -> Int? {
        guard !words.isEmpty else { return 0 }
        let t = fold(title)
        let c = fold(context)
        var allInTitle = true
        var allAtWordStart = true
        for w in words {
            if wordStart(w, in: t) != nil {
                continue
            } else if t.contains(w) {
                allAtWordStart = false
            } else if c.contains(w) {
                allInTitle = false
                allAtWordStart = false
            } else {
                return nil
            }
        }
        let tier: Int
        if t.hasPrefix(words.joined(separator: " ")) { tier = 3 }
        else if allAtWordStart { tier = 2 }
        else if allInTitle { tier = 1 }
        else { tier = 0 }
        return tier * 1000 - min(t.count, 999)
    }

    /// Where `w` starts a word in `s`: at the start, or after a space or
    /// punctuation. Text with no spaces between words (Chinese, Japanese)
    /// matches anywhere.
    static func wordStart(_ w: String, in s: String) -> String.Index? {
        guard !w.isEmpty else { return s.startIndex }
        var from = s.startIndex
        while let r = s.range(of: w, range: from..<s.endIndex) {
            if r.lowerBound == s.startIndex { return r.lowerBound }
            let before = s[s.index(before: r.lowerBound)]
            if !(before.isLetter || before.isNumber) { return r.lowerBound }
            if let first = w.first, !first.isASCII, before.isLetter, !before.isASCII { return r.lowerBound }
            from = s.index(after: r.lowerBound)
        }
        return nil
    }

    /// Folders found in the index, best first. The index already put them in
    /// order of how well the name matches; this moves names that are exactly
    /// what was typed, then names that start with it, to the top, and among
    /// those prefers folders nearer the top of the disk ("~/Projects" before
    /// "~/old/backup/Projects").
    public static func rankFolders(_ folders: [(name: String, path: String)], query: String,
                                   limit: Int) -> [String] {
        // Spaces and punctuation don't count, so "mac file" is how
        // "mac-file-explorer" and "MacFileExplorer" start.
        func squeeze(_ s: String) -> String { String(fold(s).filter { $0.isLetter || $0.isNumber }) }
        let q = squeeze(query)
        func tier(_ name: String) -> Int {
            let n = squeeze(name)
            if n == q { return 0 }
            if n.hasPrefix(q) { return 1 }
            return 2
        }
        let ranked = folders.enumerated().map { i, f in
            (tier: tier(f.name), depth: f.path.reduce(0) { $1 == "/" ? $0 + 1 : $0 }, order: i, path: f.path)
        }.sorted { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            if a.tier < 2 && a.depth != b.depth { return a.depth < b.depth }
            return a.order < b.order
        }
        var seen = Set<String>()
        var out: [String] = []
        for r in ranked where seen.insert(r.path).inserted {
            out.append(r.path)
            if out.count == limit { break }
        }
        return out
    }

    /// The search the finder runs on the index: folders whose name has
    /// every word. Each word is quoted, so "in:" or "size:" typed into the
    /// finder are looked for as names, not read as filters.
    public static func folderQuery(_ query: String) -> String? {
        let parts = query.replacingOccurrences(of: "\"", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
        guard !parts.isEmpty else { return nil }
        return "folder: " + parts.map { "\"\($0)\"" }.joined(separator: " ")
    }

    /// A typed path: "/", "~" or "~/…". Nil for anything else.
    public static func typedPath(_ query: String, home: String = NSHomeDirectory()) -> String? {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q == "~" { return home }
        if q.hasPrefix("~/") { return home + q.dropFirst() }
        if q.hasPrefix("/") { return q }
        return nil
    }

    /// A menu shortcut as the menus show it, such as "⌥⌘R" or "⇧⌘↩".
    /// `key` is the menu item's key; an uppercase letter means Shift.
    public static func shortcutLabel(key: String, control: Bool = false, option: Bool = false,
                                     shift: Bool = false, command: Bool = false) -> String {
        guard let ch = key.unicodeScalars.first else { return "" }
        var shift = shift
        let name: String
        switch ch.value {
        case 0x0D, 0x03: name = "↩"
        case 0x08, 0x7F: name = "⌫"
        case 0xF728: name = "⌦"
        case 0x09: name = "⇥"
        case 0x1B: name = "⎋"
        case 0x20: name = "Space"  // not localized: the key's printed name
        case 0xF700: name = "↑"
        case 0xF701: name = "↓"
        case 0xF702: name = "←"
        case 0xF703: name = "→"
        case 0xF729: name = "↖"
        case 0xF72B: name = "↘"
        case 0xF72C: name = "⇞"
        case 0xF72D: name = "⇟"
        case 0xF704...0xF726: name = "F\(ch.value - 0xF704 + 1)"
        default:
            let s = String(key)
            if s.count == 1, s.lowercased() != s { shift = true }
            name = s.uppercased()
        }
        return (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + name
    }
}
