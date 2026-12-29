import CryptoKit
import Darwin
import Foundation

/// Renames many items at once: a chain of rules applied in order to each
/// name. Pure logic, no files touched; the app previews the result and then
/// renames.
public struct BatchRename: Sendable, Equatable {
    public enum LetterCase: String, Sendable, CaseIterable { case lower, upper, title, sentence }
    public enum Position: String, Sendable, CaseIterable { case before, after }
    public enum DateKind: String, Sendable, CaseIterable { case created, modified }

    public enum Rule: Sendable, Equatable {
        /// Find text and replace it. With `pattern`, `find` is a regular
        /// expression (the same kind `regex:` searches use) and `with` may use
        /// $1, $2 for groups.
        case replace(find: String, with: String, matchCase: Bool, pattern: Bool)
        case changeCase(LetterCase)
        case addText(String, Position)
        /// A running number: start, step, at least `digits` digits.
        case number(start: Int, step: Int, digits: Int, Position, separator: String)
        /// The whole name becomes `text`, then the separator and a number.
        case format(text: String, start: Int, digits: Int, separator: String)
        /// The item's date in `format` (Unicode date pattern, e.g. yyyy-MM-dd).
        case addDate(DateKind, format: String, Position, separator: String)
        /// Remove characters from the start and the end.
        case remove(first: Int, last: Int)
    }

    public struct Item: Sendable, Equatable {
        public let name: String
        public let isFolder: Bool
        public let created: Date?
        public let modified: Date?
        public init(name: String, isFolder: Bool, created: Date? = nil, modified: Date? = nil) {
            self.name = name
            self.isFolder = isFolder
            self.created = created
            self.modified = modified
        }
    }

    public enum Problem: Sendable, Equatable {
        case empty
        /// "/" or ":", or a name that is "." or "..".
        case badCharacter
        case tooLong
        /// Two items in one folder would get this name.
        case duplicate
        /// Another item already in the folder has this name.
        case taken
        /// Starts with ".", which hides it.
        case hidden
    }

    public enum RuleError: Error, Sendable, Equatable {
        case badPattern(String)
    }

    /// A rename failed and some items couldn't be put back either. `stranded`
    /// are where those items are now.
    public struct RestoreError: Error, Sendable {
        public let underlying: any Error
        public let stranded: [String]
    }

    public var rules: [Rule]
    /// Rules see the whole name, extension included. Off by default, so
    /// "report.pdf" stays a .pdf.
    public var includeExtension: Bool

    public init(rules: [Rule], includeExtension: Bool = false) {
        self.rules = rules
        self.includeExtension = includeExtension
    }

    /// The longest name macOS allows: 255 UTF-16 units, counted with
    /// accents as separate marks, as the file system stores them.
    public static let maxNameUnits = 255

    public static func isTooLong(_ name: String) -> Bool {
        name.decomposedStringWithCanonicalMapping.utf16.count > maxNameUnits
    }

    // MARK: - New names

    /// The new name for each item, in order. Throws if a pattern can't be read.
    public func newNames(for items: [Item], timeZone: TimeZone = .current) throws -> [String] {
        var regexes: [Int: Pattern] = [:]
        for (i, rule) in rules.enumerated() {
            if case let .replace(find, _, matchCase, true) = rule, !find.isEmpty {
                guard let p = Pattern(find, matchCase: matchCase) else { throw RuleError.badPattern(find) }
                regexes[i] = p
            }
        }
        let dateFormatters = Dictionary(uniqueKeysWithValues: rules.enumerated().compactMap { i, rule -> (Int, DateFormatter)? in
            guard case let .addDate(_, format, _, _) = rule else { return nil }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = format
            return (i, f)
        })

        return items.enumerated().map { index, item in
            var base = item.name
            var ext = ""
            // Folders keep their whole name; files and packages (an .app, a
            // .key) keep their extension unless asked.
            if !includeExtension && !item.isFolder {
                let ns = item.name as NSString
                if !ns.pathExtension.isEmpty && ns.deletingPathExtension.count > 0 {
                    base = ns.deletingPathExtension
                    ext = "." + ns.pathExtension
                }
            }
            for (i, rule) in rules.enumerated() {
                base = BatchRename.apply(rule, to: base, item: item, index: index, regex: regexes[i], dates: dateFormatters[i])
            }
            return base + ext
        }
    }

    static func apply(_ rule: Rule, to name: String, item: Item, index: Int,
                      regex: Pattern?, dates: DateFormatter?) -> String {
        switch rule {
        case let .replace(find, with, matchCase, pattern):
            guard !find.isEmpty else { return name }
            if pattern, let regex { return regex.replace(in: name, with: with) }
            return name.replacingOccurrences(of: find, with: with, options: matchCase ? [] : [.caseInsensitive])
        case let .changeCase(c):
            switch c {
            case .lower: return name.lowercased()
            case .upper: return name.uppercased()
            case .title: return name.capitalized
            case .sentence:
                let lower = name.lowercased()
                guard let first = lower.first else { return lower }
                return first.uppercased() + lower.dropFirst()
            }
        case let .addText(text, position):
            return position == .before ? text + name : name + text
        case let .number(start, step, digits, position, separator):
            let n = number(start + index * step, digits: digits)
            return position == .before ? n + separator + name : name + separator + n
        case let .format(text, start, digits, separator):
            return text + separator + number(start + index, digits: digits)
        case let .addDate(kind, _, position, separator):
            guard let date = kind == .created ? item.created : item.modified, let dates else { return name }
            let d = dates.string(from: date)
            return position == .before ? d + separator + name : name + separator + d
        case let .remove(first, last):
            let chars = Array(name)
            let a = min(max(first, 0), chars.count)
            let b = max(a, chars.count - max(last, 0))
            return String(chars[a..<b])
        }
    }

    static func number(_ n: Int, digits: Int) -> String {
        let s = String(abs(n))
        let padded = s.count < digits ? String(repeating: "0", count: digits - s.count) + s : s
        return n < 0 ? "-" + padded : padded
    }

    // MARK: - Checks

    /// What's wrong with each new name, if anything. `folders[i]` groups items
    /// that share a folder (any hashable value, e.g. the folder's path).
    /// `taken(i, name)` says whether something other than the batch's own
    /// items already uses that name in item i's folder.
    public static func problems<F: Hashable>(newNames: [String], oldNames: [String], folders: [F],
                                             taken: (Int, String) -> Bool) -> [Problem?] {
        precondition(newNames.count == oldNames.count && oldNames.count == folders.count)
        // Compare as the Mac's default (case- and form-insensitive) disk does.
        func key(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
        var count: [F: [String: Int]] = [:]
        for (i, n) in newNames.enumerated() { count[folders[i], default: [:]][key(n), default: 0] += 1 }
        return newNames.enumerated().map { i, n in
            if n.isEmpty || n.allSatisfy({ $0 == " " }) { return .empty }
            if n == "." || n == ".." || n.contains("/") || n.contains(":") || n.contains("\0") { return .badCharacter }
            if isTooLong(n) { return .tooLong }
            if n.hasPrefix(".") && !oldNames[i].hasPrefix(".") { return .hidden }
            if (count[folders[i]]?[key(n)] ?? 0) > 1 { return .duplicate }
            if key(n) != key(oldNames[i]) && taken(i, n) { return .taken }
            return nil
        }
    }

    // MARK: - Renaming on disk

    /// Renames each URL to the new name in its own folder, so that either all
    /// of them get their new names or none do, and returns (old, new) for
    /// each item that changed, with `new` where it ends up.
    ///
    /// Each item is renamed straight to its new name, and a rename never
    /// replaces anything. Items inside a folder that's being renamed go
    /// first. A name held by another item in the batch waits for that item to
    /// move; a cycle of them (A→B, B→A) moves one aside under a hidden name
    /// that keeps the old one (".mfe-rename-1a2b3c4d-A"), so even a crash
    /// mid-way leaves it findable. On any failure every finished rename is
    /// put back and the error is thrown; if something can't be put back,
    /// `RestoreError` says where it is.
    ///
    /// With a `journal`, each rename is written down as it happens and the
    /// file is removed when the batch is done or put back, so a batch cut
    /// off by a crash can be put back later.
    @discardableResult
    public static func perform(_ urls: [URL], to names: [String], journal: Journal? = nil) throws -> [(from: URL, to: URL)] {
        precondition(urls.count == names.count)
        defer { journal?.finish() }
        struct Step { let original: URL; var from: URL; let to: URL; var id: SafeFile.Identity? }
        var steps: [Step] = []
        for (url, name) in zip(urls, names) where name != url.lastPathComponent {
            steps.append(Step(original: url, from: url, to: url.deletingLastPathComponent().appendingPathComponent(name),
                              id: SafeFile.identity(url.path)))
        }
        // Deepest first, so an item moves before the folder it's in.
        steps = steps.enumerated().sorted { a, b in
            let da = a.element.from.pathComponents.count, db = b.element.from.pathComponents.count
            return da != db ? da > db : a.offset < b.offset
        }.map(\.element)

        var done: [(from: URL, to: URL)] = []
        do {
            var pending = Array(steps.indices)
            while !pending.isEmpty {
                var waiting: [Int] = []
                for i in pending {
                    do {
                        try SafeFile.move(steps[i].from.path, to: steps[i].to.path, journal)
                        done.append((steps[i].from, steps[i].to))
                    } catch let e as POSIXError where e.code == .EEXIST {
                        // Held by another item in the batch that hasn't moved
                        // yet: try again once it has.
                        let holder = SafeFile.identity(steps[i].to.path)
                        let heldByBatch = holder != nil && pending.contains { $0 != i && steps[$0].id == holder }
                        guard heldByBatch else { throw e }
                        waiting.append(i)
                    }
                }
                if !waiting.isEmpty && waiting.count == pending.count {
                    // Nothing could move: a cycle. Move one aside.
                    let i = waiting[0]
                    let folder = steps[i].from.deletingLastPathComponent()
                    var aside = ".mfe-rename-\(UUID().uuidString.prefix(8).lowercased())-\(steps[i].original.lastPathComponent)"
                    while isTooLong(aside) { aside.removeLast() }
                    let temp = folder.appendingPathComponent(aside)
                    try SafeFile.move(steps[i].from.path, to: temp.path, journal)
                    done.append((steps[i].from, temp))
                    steps[i].from = temp
                }
                pending = waiting
            }
        } catch {
            var stranded: [String] = []
            for d in done.reversed() {
                do { try SafeFile.move(d.to.path, to: d.from.path) } catch { stranded.append(d.to.path) }
            }
            if !stranded.isEmpty { throw RestoreError(underlying: error, stranded: stranded) }
            throw error
        }
        // Where each item ended up: a renamed folder moves what's inside it.
        let moves = steps.map { ($0.original, $0.to) }
        return steps.map { s in (s.original, relocated(s.to, by: moves)) }
    }

    // MARK: - Journal

    /// Where journals of batch renames go while they run.
    public static var journalFolder: URL { IndexLocations.supportDirectory.appendingPathComponent("Renames", isDirectory: true) }

    /// A new journal for one batch, or nil without a key to protect it.
    public static func newJournal(key: SymmetricKey?, folder: URL = journalFolder) -> Journal? {
        key.flatMap { Journal(url: folder.appendingPathComponent("rename-\(UUID().uuidString).journal"), key: $0) }
    }

    /// One batch's journal: a line for each rename done, so a batch cut off
    /// by a crash can be put back.
    ///
    /// The app may be allowed to reach folders that other programs aren't, so
    /// a journal it acted on blindly would let any program have files
    /// renamed by leaving a made-up one here. So each line is encrypted and
    /// authenticated with a key only this app can read from the Keychain,
    /// tied to this file's name and its place in it. A journal with any line
    /// that isn't ours is not used at all. And what one can do is limited:
    /// give an item its old name, in the folder it's in, if it's still the
    /// very same item, after the user has agreed.
    public final class Journal: @unchecked Sendable {
        struct Line: Codable {
            let from: String
            let to: String
            let id: SafeFile.Identity
            /// The drive's own ID. Its number in `id` can be another one
            /// after a restart or once it's connected again.
            var drive: String?

            /// Whether the item this is about is at `path`.
            func isAt(_ path: String) -> Bool {
                guard let now = SafeFile.identity(path) else { return false }
                return now == id || drive != nil && now.isSameFile(as: id) && Journal.driveID(path) == drive
            }
        }

        static func driveID(_ path: String) -> String? {
            let folder = URL(fileURLWithPath: (path as NSString).deletingLastPathComponent, isDirectory: true)
            return try? folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        }

        private var drives: [String: String?] = [:]
        private func drive(of path: String) -> String? {
            let folder = (path as NSString).deletingLastPathComponent
            if let known = drives[folder] { return known }
            let id = Journal.driveID(path)
            drives[folder] = .some(id)
            return id
        }

        public let url: URL
        private let key: SymmetricKey
        private let fd: Int32
        private var count = 0
        private var length: off_t = 0

        init?(url: URL, key: SymmetricKey) {
            let folder = SafeFile.makeOwnFolder(url.deletingLastPathComponent())
            guard folder >= 0 else { return nil }
            defer { close(folder) }
            fd = openat(folder, url.lastPathComponent, O_CREAT | O_EXCL | O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            flock(fd, LOCK_EX | LOCK_NB)  // in use: another copy of the app leaves it alone
            self.url = url
            self.key = Journal.lineKey(key)
        }

        deinit { close(fd) }

        private static func lineKey(_ key: SymmetricKey) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("MacFileExplorer rename journal 1".utf8), outputByteCount: 32)
        }

        private static func context(_ url: URL, _ n: Int) -> Data { Data("\(url.lastPathComponent)|\(n)".utf8) }

        /// Written down before the rename, so there's no moment when one is
        /// done but not recorded; one that then didn't happen is ignored.
        /// Throws if it can't be written, as when the disk is full: then the
        /// rename mustn't go ahead.
        func note(from: String, to: String, id: SafeFile.Identity?) throws {
            guard let id, let data = try? JSONEncoder().encode(Line(from: from, to: to, id: id, drive: drive(of: from))),
                  let sealed = try? AES.GCM.seal(data, using: key, authenticating: Journal.context(url, count)).combined else { return }
            let line = Array(sealed.base64EncodedData()) + [UInt8(ascii: "\n")]
            let written = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            guard written == line.count else {
                let code = written < 0 ? errno : ENOSPC
                ftruncate(fd, length)  // half a line would spoil the rest
                throw SafeFile.error(code, from)
            }
            length += off_t(written)
            count += 1
            if count == 1 || count % 200 == 0 { fsync(fd) }
        }

        /// The batch is done, put back, or dealt with: nothing to recover.
        func finish() { Journal.remove(url) }

        /// Removes one journal, from its open folder, so a link put there
        /// can't lead to anything else.
        static func remove(_ url: URL) {
            let folder = SafeFile.openOwnFolder(url.deletingLastPathComponent())
            guard folder >= 0 else { return }
            unlinkat(folder, url.lastPathComponent, 0)
            close(folder)
        }

        /// The renames in a journal, or nil if any of it isn't ours. A last
        /// line without its line break was cut off while being written, and
        /// is left out.
        static func read(_ url: URL, in folder: Int32, key: SymmetricKey) -> [Line]? {
            guard let data = SafeFile.read(url.lastPathComponent, in: folder, limit: 256 << 20) else { return nil }
            let key = lineKey(key)
            var out: [Line] = []
            var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            lines.removeLast()
            if lines.isEmpty && !data.isEmpty { return nil }
            for (n, raw) in lines.enumerated() {
                guard let sealed = Data(base64Encoded: Data(raw)), let box = try? AES.GCM.SealedBox(combined: sealed),
                      let plain = try? AES.GCM.open(box, using: key, authenticating: context(url, n)),
                      let line = try? JSONDecoder().decode(Line.self, from: plain) else { return nil }
                out.append(line)
            }
            return out
        }
    }

    /// A batch rename that was cut off: what it had renamed by then.
    public struct Interrupted: Sendable {
        let url: URL
        let lines: [Journal.Line]
        /// How many items have new names.
        public var count: Int { names.count }
        /// The new names, to show.
        public var names: [String] {
            var seen = Set<String>()
            return lines.filter { $0.isAt($0.to) && seen.insert($0.to).inserted }
                .map { ($0.to as NSString).lastPathComponent }
        }
    }

    /// Batch renames that were cut off and can be put back. Changes nothing
    /// but this folder, and only this app's journals in it; anything else
    /// there isn't used and is left alone.
    public static func interrupted(key: SymmetricKey, folder: URL = journalFolder) -> [Interrupted] {
        let dir = SafeFile.openOwnFolder(folder)
        guard dir >= 0 else { return [] }
        defer { close(dir) }
        return SafeFile.names(inFolder: dir).filter { $0.hasSuffix(".journal") }.compactMap { name in
            let url = folder.appendingPathComponent(name)
            let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            if flock(fd, LOCK_EX | LOCK_NB) != 0 { return nil }  // still running
            guard let lines = Journal.read(url, in: dir, key: key), lines.allSatisfy(staysInFolder) else { return nil }
            let batch = Interrupted(url: url, lines: lines)
            if batch.count > 0 { return batch }
            // Nothing to put back, unless its drive just isn't connected, or
            // what's there can't be told for sure: kept, to be safe.
            if !isAway(lines), !lines.contains(where: { SafeFile.exists($0.to) }) { unlinkat(dir, name, 0) }
            return nil
        }
    }

    private static func isAway(_ lines: [Journal.Line]) -> Bool {
        lines.contains { !SafeFile.exists(($0.to as NSString).deletingLastPathComponent) }
    }

    /// An old name in the same folder: all a journal may ask for.
    private static func staysInFolder(_ line: Journal.Line) -> Bool {
        let from = line.from as NSString, to = line.to as NSString
        let name = from.lastPathComponent
        return from.deletingLastPathComponent == to.deletingLastPathComponent && line.from.hasPrefix("/")
            && !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    /// Gives the items of a cut-off batch their old names back, newest
    /// change first, each only if its old name is free. Returns how many went
    /// back and where the others are.
    public static func putBack(_ batch: Interrupted) -> (restored: Int, left: [String]) {
        var restored = 0
        var left: [String] = []
        for line in batch.lines.reversed() {
            // Checked here, one by one: putting one back can be what brings
            // the next into place, as with a swap or a renamed folder.
            guard staysInFolder(line), line.isAt(line.to) else {
                // Never renamed, or back already.
                if !SafeFile.exists(line.to) || line.isAt(line.from) { continue }
                left.append(line.to)
                continue
            }
            guard (try? SafeFile.move(line.to, to: line.from)) != nil else {
                left.append(line.to)
                continue
            }
            restored += 1
        }
        // Some may be on a drive that isn't connected: kept for when it is.
        if !isAway(batch.lines) { Journal.remove(batch.url) }
        return (restored, left)
    }

    /// Keeps the new names.
    public static func forget(_ batch: Interrupted) { Journal.remove(batch.url) }

    /// `url` after the folders it's in were renamed.
    public static func relocated(_ url: URL, by moves: [(from: URL, to: URL)]) -> URL {
        var path = url.path
        for (from, to) in moves {
            let prefix = from.path + "/"
            if path.hasPrefix(prefix) { path = to.path + "/" + path.dropFirst(prefix.count) }
        }
        return URL(fileURLWithPath: path)
    }
}

extension SafeFile {
    /// Moves an item, writing it in the journal first. On FAT and exFAT an
    /// item's number changes as it moves, so there it's written again after.
    static func move(_ from: String, to: String, _ journal: BatchRename.Journal?) throws {
        let id = identity(from)
        try journal?.note(from: from, to: to, id: id)
        try move(from, to: to)
        if let now = identity(to), now != id { try? journal?.note(from: from, to: to, id: now) }
    }
}

// MARK: - Patterns

/// A Replace Text pattern: the system's POSIX regular expressions with the
/// enhanced syntax, as `regex:` searches use. They run in time proportional
/// to the name, so no pattern can freeze the window; back-references, the
/// one feature that would allow that, are refused.
final class Pattern: @unchecked Sendable {
    private var re = regex_t()
    private let groups: Int

    init?(_ pattern: String, matchCase: Bool) {
        guard RegexCheck.problem(pattern) == nil else { return nil }
        var flags = REG_EXTENDED | REG_ENHANCED
        if !matchCase { flags |= REG_ICASE }
        guard regcomp(&re, pattern, flags) == 0 else { return nil }
        groups = Int(re.re_nsub)
    }

    deinit { regfree(&re) }

    /// Replaces every match. In `template`, $0 is the whole match and $1 …
    /// $9 its groups; a backslash makes the next character literal.
    func replace(in name: String, with template: String) -> String {
        let bytes = Array(name.utf8)
        var cstr = bytes.map { CChar(bitPattern: $0) }
        cstr.append(0)
        var out: [UInt8] = []
        var pos = 0
        var match = [regmatch_t](repeating: regmatch_t(), count: 10)
        while pos <= bytes.count {
            match[0].rm_so = regoff_t(pos)
            match[0].rm_eo = regoff_t(bytes.count)
            let flags = REG_STARTEND | (pos > 0 ? REG_NOTBOL : 0)
            guard regexec(&re, cstr, 10, &match, flags) == 0 else { break }
            let so = Int(match[0].rm_so), eo = Int(match[0].rm_eo)
            guard so >= pos, eo >= so, eo <= bytes.count else { break }
            out += bytes[pos..<so]
            out += expand(template, match: match, bytes: bytes)
            if eo == so {
                // An empty match: keep the next character and go on after it.
                guard so < bytes.count else { pos = bytes.count + 1; break }
                var n = 1
                while so + n < bytes.count && bytes[so + n] & 0xC0 == 0x80 { n += 1 }
                out += bytes[so..<(so + n)]
                pos = so + n
            } else {
                pos = eo
            }
        }
        if pos < bytes.count { out += bytes[pos...] }
        return String(decoding: out, as: UTF8.self)
    }

    private func expand(_ template: String, match: [regmatch_t], bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        let t = Array(template.utf8)
        var i = 0
        while i < t.count {
            let c = t[i]
            if c == UInt8(ascii: "\\"), i + 1 < t.count {
                out.append(t[i + 1])
                i += 2
            } else if c == UInt8(ascii: "$"), i + 1 < t.count, (48...57).contains(t[i + 1]) {
                let g = Int(t[i + 1] - 48)
                if g <= groups, match[g].rm_so >= 0, match[g].rm_eo >= match[g].rm_so {
                    out += bytes[Int(match[g].rm_so)..<Int(match[g].rm_eo)]
                }
                i += 2
            } else {
                out.append(c)
                i += 1
            }
        }
        return out
    }
}
