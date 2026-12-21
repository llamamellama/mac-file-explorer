import CFileScan
import CryptoKit
import Foundation
import Testing
@testable import ExplorerCore

/// The temporary folder by its real path. The scanner refuses paths that go
/// through a symlink, and /var is one; `resolvingSymlinksInPath()` would turn
/// /private/var back into /var, so ask the system instead.
let realTemporaryDirectory: URL = {
    guard let p = realpath(NSTemporaryDirectory(), nil) else { return FileManager.default.temporaryDirectory }
    defer { free(p) }
    return URL(fileURLWithPath: String(cString: p), isDirectory: true)
}()

/// Builds a small folder tree in a temporary directory.
final class TempTree {
    let root: URL

    init() throws {
        root = realTemporaryDirectory
            .appendingPathComponent("mfe-tests-\(UUID().uuidString)")
            
        let files = [
            "Documents/Quarterly Report.pdf",
            "Documents/report-draft.docx",
            "Documents/Taxes/2024 taxes.xlsx",
            "Pictures/IMG_0001.jpg",
            "Pictures/IMG_0002.JPG",
            "Pictures/vacation/beach.png",
            "Music/謝罪会見.m4a",
            "Music/Cafe\u{301} del Mar.mp3",
            "Projects/mac-file-explorer/README.md",
            "Projects/mac-file-explorer/Sources/main.swift",
            "Projects/Windows11Features.txt",
            ".hidden/secret.txt",
            "Library/Caches/cache.db",
            "Big/huge.bin",
        ]
        for f in files {
            let url = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        try Data(count: 3 * 1024 * 1024).write(to: root.appendingPathComponent("Big/huge.bin"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Applications/Tool.app/Contents"),
                                                withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("Applications/Tool.app/Contents/Info.plist"))
    }

    var path: String { root.path }

    func build() -> FileIndex {
        IndexBuilder.build(configuration: IndexConfiguration(roots: [path], hasFullDiskAccess: true))!
    }

    deinit { try? FileManager.default.removeItem(at: root) }
}

func names(_ r: SearchResult?) -> [String] {
    guard let r else { return [] }
    return (0..<r.count).map { r.info(at: $0).name }
}

@Suite struct ScannerTests {
    @Test func scansEverything() throws {
        let t = try TempTree()
        let idx = t.build()
        // 14 files + 3 app files/folders + folders.
        #expect(idx.liveCount > 20)
        #expect(idx.childNames(ofPath: t.path + "/Documents").sorted() ==
                ["Quarterly Report.pdf", "Taxes", "report-draft.docx"].sorted())
        let huge = idx.lookup(path: t.path + "/Big/huge.bin")!
        #expect(idx.info(huge).size == 3 * 1024 * 1024)
        #expect(idx.path(of: huge) == t.path + "/Big/huge.bin")
        let app = idx.lookup(path: t.path + "/Applications/Tool.app")!
        #expect(idx.info(app).isPackage)
    }
}

@Suite struct SearchTests {
    @Test func substringIsCaseInsensitive() throws {
        let t = try TempTree()
        let idx = t.build()
        let r = SearchEngine.search("report", options: SearchOptions(), in: idx)
        #expect(Set(names(r)) == ["Quarterly Report.pdf", "report-draft.docx"])
        // Name that starts with the term ranks first.
        #expect(names(r).first == "report-draft.docx")
    }

    @Test func multipleWordsAreAnd() throws {
        let t = try TempTree()
        let idx = t.build()
        #expect(names(SearchEngine.search("quarterly pdf", options: SearchOptions(), in: idx)) == ["Quarterly Report.pdf"])
        // Joined-up names match split words.
        #expect(names(SearchEngine.search("windows 11 features", options: SearchOptions(), in: idx)) == ["Windows11Features.txt"])
    }

    @Test func orAndNot() throws {
        let t = try TempTree()
        let idx = t.build()
        #expect(Set(names(SearchEngine.search("beach | taxes", options: SearchOptions(), in: idx)))
                == ["beach.png", "2024 taxes.xlsx", "Taxes"])
        #expect(names(SearchEngine.search("report -pdf", options: SearchOptions(), in: idx)) == ["report-draft.docx"])
    }

    @Test func wildcards() throws {
        let t = try TempTree()
        let idx = t.build()
        #expect(Set(names(SearchEngine.search("img_????.jpg", options: SearchOptions(), in: idx)))
                == ["IMG_0001.jpg", "IMG_0002.JPG"])
        #expect(names(SearchEngine.search("*.png", options: SearchOptions(), in: idx)) == ["beach.png"])
    }

    @Test func filters() throws {
        let t = try TempTree()
        let idx = t.build()
        #expect(Set(names(SearchEngine.search("ext:jpg;png", options: SearchOptions(), in: idx)))
                == ["IMG_0001.jpg", "IMG_0002.JPG", "beach.png"])
        #expect(Set(names(SearchEngine.search("kind:image", options: SearchOptions(), in: idx)))
                == ["IMG_0001.jpg", "IMG_0002.JPG", "beach.png"])
        #expect(names(SearchEngine.search("size:>1mb", options: SearchOptions(), in: idx)) == ["huge.bin"])
        #expect(names(SearchEngine.search("size:large", options: SearchOptions(), in: idx)) == ["huge.bin"])
        #expect(names(SearchEngine.search("folder:vacation", options: SearchOptions(), in: idx)) == ["vacation"])
        #expect(names(SearchEngine.search("kind:app", options: SearchOptions(), in: idx)) == ["Tool.app"])
        #expect(names(SearchEngine.search("beach dm:today", options: SearchOptions(), in: idx)) == ["beach.png"])
        #expect(names(SearchEngine.search("beach dm:lastyear", options: SearchOptions(), in: idx)).isEmpty)
    }

    /// dc: filters on the date created and dm: on the date modified.
    @Test func createdAndModifiedAreSeparate() throws {
        let t = try TempTree()
        let fm = FileManager.default
        func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s + "T12:00:00Z")! }
        // Set the creation date first: macOS moves it back if the modified
        // date is set earlier than it.
        let beach = t.root.appendingPathComponent("Pictures/vacation/beach.png").path
        try fm.setAttributes([.creationDate: date("2020-03-15")], ofItemAtPath: beach)
        try fm.setAttributes([.modificationDate: date("2025-01-10")], ofItemAtPath: beach)
        let jpg = t.root.appendingPathComponent("Pictures/IMG_0001.jpg").path
        try fm.setAttributes([.creationDate: date("2019-06-01")], ofItemAtPath: jpg)
        try fm.setAttributes([.modificationDate: date("2026-06-01")], ofItemAtPath: jpg)

        let config = IndexConfiguration(roots: [t.path], hasFullDiskAccess: true)
        let idx = IndexBuilder.build(configuration: config)!
        func find(_ q: String) -> Set<String> { Set(names(SearchEngine.search(q, options: SearchOptions(), in: idx))) }
        #expect(find("ext:png;jpg dc:2020") == ["beach.png"])
        #expect(find("ext:png;jpg datecreated:2020-03") == ["beach.png"])
        #expect(find("ext:png;jpg dc:2019") == ["IMG_0001.jpg"])
        #expect(find("ext:png;jpg dm:2025") == ["beach.png"])
        #expect(find("ext:png;jpg dm:2020").isEmpty)
        #expect(find("ext:png;jpg dc:today") == ["IMG_0002.JPG"])
        #expect(find("ext:png;jpg -dc:today") == ["beach.png", "IMG_0001.jpg"])

        let r = SearchEngine.search("ext:png;jpg", options: SearchOptions(), in: idx)!
        #expect(names(r.sorted(by: .created, ascending: true)) == ["IMG_0001.jpg", "beach.png", "IMG_0002.JPG"])
        #expect(names(r.sorted(by: .modified, ascending: true)) == ["beach.png", "IMG_0001.jpg", "IMG_0002.JPG"])

        // A refresh picks up a changed creation date.
        let img2 = t.root.appendingPathComponent("Pictures/IMG_0002.JPG").path
        try fm.setAttributes([.creationDate: date("2020-03-15")], ofItemAtPath: img2)
        idx.refresh(directories: [(t.root.appendingPathComponent("Pictures").path, false)], configuration: config)
        #expect(find("ext:png;jpg dc:2020") == ["beach.png", "IMG_0002.JPG"])
    }

    @Test func pathTermsAndScope() throws {
        let t = try TempTree()
        let idx = t.build()
        #expect(names(SearchEngine.search("explorer/readme", options: SearchOptions(), in: idx)) == ["README.md"])
        var opts = SearchOptions()
        opts.scopePath = t.path + "/Pictures"
        #expect(Set(names(SearchEngine.search("ext:jpg;png", options: opts, in: idx)))
                == ["IMG_0001.jpg", "IMG_0002.JPG", "beach.png"])
        opts.scopePath = t.path + "/Documents"
        #expect(names(SearchEngine.search("ext:jpg;png", options: opts, in: idx)).isEmpty)
        // Scope with no other terms lists everything below the folder.
        opts.scopePath = t.path + "/Pictures/vacation"
        #expect(names(SearchEngine.search("", options: opts, in: idx)) == ["beach.png"])
    }

    @Test func unicodeNames() throws {
        let t = try TempTree()
        let idx = t.build()
        #expect(names(SearchEngine.search("謝罪", options: SearchOptions(), in: idx)) == ["謝罪会見.m4a"])
        // Decomposed é in the file name matches a typed precomposed é.
        #expect(names(SearchEngine.search("café", options: SearchOptions(), in: idx)).count == 1)
        // Full-width letters match.
        #expect(names(SearchEngine.search("ＲＥＡＤＭＥ", options: SearchOptions(), in: idx)) == ["README.md"])
    }

    /// Folder sizes come from the index: every file inside, at any depth.
    @Test func folderTotals() throws {
        let t = try TempTree()
        let locked = t.root.appendingPathComponent("Locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(count: 10).write(to: locked.appendingPathComponent("inside.bin"))
        chmod(locked.path, 0)
        defer { chmod(locked.path, 0o755) }

        let config = IndexConfiguration(roots: [t.path], hasFullDiskAccess: true)
        let idx = IndexBuilder.build(configuration: config)!
        let totals = try #require(idx.folderTotals(inside: t.path))
        #expect(totals["Big"] == FolderTotal(bytes: 3 * 1024 * 1024, files: 1, complete: true))
        #expect(totals["Documents"] == FolderTotal(bytes: 3, files: 3, complete: true))
        #expect(totals["Pictures"]?.files == 3)
        #expect(idx.folderTotals(inside: t.path + "/Applications")?["Tool.app"] == FolderTotal(bytes: 1, files: 1, complete: true))
        // A folder it couldn't read is marked, so the size shows as "at least".
        #expect(totals["Locked"]?.complete == false)
        #expect(idx.folderTotals(inside: t.path + "/Nope") == nil)

        // A folder that becomes unreadable is marked; readable again, it's cleared.
        let music = t.root.appendingPathComponent("Music")
        chmod(music.path, 0)
        idx.refresh(directories: [(music.path, false)], configuration: config)
        #expect(idx.folderTotal(path: music.path)?.complete == false)
        chmod(music.path, 0o755)
        idx.refresh(directories: [(music.path, false)], configuration: config)
        #expect(idx.folderTotal(path: music.path)?.complete == true)

        // Totals follow changes.
        let docs = t.root.appendingPathComponent("Documents")
        try Data(count: 100).write(to: docs.appendingPathComponent("Taxes/receipt.pdf"))
        try FileManager.default.removeItem(at: docs.appendingPathComponent("report-draft.docx"))
        idx.refresh(directories: [(docs.path, true)], configuration: config)
        #expect(idx.folderTotal(path: docs.path) == FolderTotal(bytes: 102, files: 3, complete: true))
    }

    /// Grouping by folder keeps the best match first and each folder together.
    @Test func groupedByFolder() throws {
        let t = try TempTree()
        let idx = t.build()
        let r = try #require(SearchEngine.search("ext:jpg;png;pdf", options: SearchOptions(), in: idx))
            .sorted(by: .name, ascending: true)
        let g = try #require(r.groupedByFolder())
        #expect(g.result.count == r.count)
        #expect(g.folders.map { ($0.path as NSString).lastPathComponent } == ["vacation", "Pictures", "Documents"])
        #expect(g.folders.map(\.range.count) == [1, 2, 1])
        #expect(names(g.result) == ["beach.png", "IMG_0001.jpg", "IMG_0002.JPG", "Quarterly Report.pdf"])
        #expect(r.groupedByFolder(limit: 3) == nil)
    }

    /// Accents don't matter, but Japanese voiced kana stay distinct.
    @Test func accentsAreIgnored() throws {
        let t = try TempTree()
        for name in ["Documents/déjà vu.txt", "Music/がっこう.m4a", "Music/かっこう.m4a"] {
            try Data("x".utf8).write(to: t.root.appendingPathComponent(name))
        }
        let idx = t.build()
        func find(_ q: String, _ o: SearchOptions = SearchOptions()) -> Set<String> {
            Set(names(SearchEngine.search(q, options: o, in: idx)))
        }
        #expect(find("deja") == ["déjà vu.txt"])
        #expect(find("DÉJÀ") == ["déjà vu.txt"])
        #expect(find("cafe del") == ["Café del Mar.mp3"])
        #expect(find("かっこう") == ["かっこう.m4a"])
        #expect(find("がっこう") == ["がっこう.m4a"])
        // Match Case compares the name exactly, accents included.
        var exact = SearchOptions()
        exact.matchCase = true
        #expect(find("deja", exact).isEmpty)
        #expect(find("déjà", exact) == ["déjà vu.txt"])
    }

    /// Parentheses group words; NOT can apply to a whole group.
    @Test func parentheses() throws {
        let t = try TempTree()
        try Data("x".utf8).write(to: t.root.appendingPathComponent("Pictures/IMG(1).jpg"))
        let idx = t.build()
        func find(_ q: String) -> Set<String> { Set(names(SearchEngine.search(q, options: SearchOptions(), in: idx))) }
        #expect(find("(beach OR taxes) ext:png") == ["beach.png"])
        #expect(find("(report OR readme) -(pdf OR md)") == ["report-draft.docx"])
        #expect(find("(quarterly report) OR beach") == ["Quarterly Report.pdf", "beach.png"])
        #expect(find("NOT (ext:jpg OR ext:pdf) kind:image") == ["beach.png"])
        // A parenthesis inside a word is part of the name.
        #expect(find("IMG(1)") == ["IMG(1).jpg"])
        // An unclosed group still works.
        #expect(find("(beach OR taxes") == ["beach.png", "2024 taxes.xlsx", "Taxes"])
        // Too many combinations are cut, with a warning.
        let big = SearchQuery.parse("(a b c d e f g h) OR (i j k l m n o p) OR (q r s t u v w x)")
        #expect(big.groups.count == SearchQuery.maxGroups)
        #expect(!big.warnings.isEmpty)
        // "kind:image;video" means either; "-kind:image;video" means neither.
        #expect(SearchQuery.parse("kind:image;video").groups.count == 1)
        #expect(SearchQuery.parse("-kind:image;video").groups.count == 2)
    }

    /// regex: matches names with POSIX regular expressions.
    @Test func regexPatterns() throws {
        let t = try TempTree()
        let idx = t.build()
        func find(_ q: String, _ o: SearchOptions = SearchOptions()) -> Set<String> {
            Set(names(SearchEngine.search(q, options: o, in: idx)))
        }
        #expect(find(#"regex:^IMG_\d{4}\.jpe?g$"#) == ["IMG_0001.jpg", "IMG_0002.JPG"])
        #expect(find(#"regex:"^img_000[12]\.JPG$""#) == ["IMG_0001.jpg", "IMG_0002.JPG"])
        var exact = SearchOptions()
        exact.matchCase = true
        #expect(find(#"regex:\.JPG$"#, exact) == ["IMG_0002.JPG"])
        #expect(find(#"kind:image -regex:^IMG"#) == ["beach.png"])
        // Bad patterns and back-references give a warning and match nothing extra.
        #expect(!SearchQuery.parse("regex:([").warnings.isEmpty)
        #expect(!SearchQuery.parse(#"regex:(a)\1"#).warnings.isEmpty)
        #expect(SearchQuery.parse(#"regex:(a)\1"#).groups.isEmpty)
    }

    @Test func hiddenAndSystemOptions() throws {
        let t = try TempTree()
        let idx = t.build()
        #expect(names(SearchEngine.search("secret", options: SearchOptions(), in: idx)) == ["secret.txt"])
        var opts = SearchOptions()
        opts.includeHidden = false
        #expect(names(SearchEngine.search("secret", options: opts, in: idx)).isEmpty)
        opts = SearchOptions()
        opts.includeSystem = false
        #expect(names(SearchEngine.search("info.plist", options: opts, in: idx)).isEmpty)
        #expect(names(SearchEngine.search("info.plist", options: SearchOptions(), in: idx)) == ["Info.plist"])
    }

    @Test func matchCase() throws {
        let t = try TempTree()
        let idx = t.build()
        var opts = SearchOptions()
        opts.matchCase = true
        #expect(names(SearchEngine.search("JPG", options: opts, in: idx)) == ["IMG_0002.JPG"])
    }

    @Test func sorting() throws {
        let t = try TempTree()
        let idx = t.build()
        let r = SearchEngine.search("ext:jpg;png;pdf", options: SearchOptions(), in: idx)!
        #expect(names(r.sorted(by: .name, ascending: true)) == ["beach.png", "IMG_0001.jpg", "IMG_0002.JPG", "Quarterly Report.pdf"])
    }

    /// Relevance puts real word matches first and matches inside a word last.
    @Test func relevanceRanksWordMatchesFirst() throws {
        let root = realTemporaryDirectory
            .appendingPathComponent("mfe-rank-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["latest.txt", "contest-results.csv", "Test plan.docx", "test", "test.md",
                     "unit-tests.log", "MyTestCase.swift", "report2024test.txt", "latest test notes.txt"]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for f in files { try Data("x".utf8).write(to: root.appendingPathComponent(f)) }
        let idx = IndexBuilder.build(configuration: IndexConfiguration(roots: [root.path], hasFullDiskAccess: true))!
        let wordMatches = [
            "test", "test.md",                                    // the whole name
            "Test plan.docx",                                     // starts with it
            "unit-tests.log", "MyTestCase.swift", "report2024test.txt", "latest test notes.txt",  // a word starts with it
        ]
        // By default, as in Windows, a match inside a word doesn't count.
        #expect(names(SearchEngine.search("test", options: SearchOptions(), in: idx)) == wordMatches)
        // Match Inside Words adds those, ranked last.
        var inside = SearchOptions()
        inside.matchInsideWords = true
        #expect(names(SearchEngine.search("test", options: inside, in: idx)) == wordMatches + ["latest.txt", "contest-results.csv"])
        // Each word of a multi-word search follows the same rule.
        #expect(names(SearchEngine.search("notes latest", options: SearchOptions(), in: idx)) == ["latest test notes.txt"])
        #expect(names(SearchEngine.search("otes", options: SearchOptions(), in: idx)).isEmpty)
        #expect(SearchQuery.parse("IMG_*.jpg tax -draft ext:pdf").highlightTerms == ["IMG_", ".jpg", "tax"])
    }

    /// Japanese and Chinese names have no spaces, so their words match anywhere.
    @Test func scriptsWithoutSpacesMatchAnywhere() throws {
        let t = try TempTree()
        let idx = t.build()
        #expect(names(SearchEngine.search("会見", options: SearchOptions(), in: idx)) == ["謝罪会見.m4a"])
        #expect(names(SearchEngine.search("features", options: SearchOptions(), in: idx)) == ["Windows11Features.txt"])
        #expect(names(SearchEngine.search("indows", options: SearchOptions(), in: idx)).isEmpty)
    }
}

@Suite struct UpdateTests {
    /// Many changes in a folder with hundreds of entries are applied
    /// correctly through the per-folder name map.
    @Test func bigFolderRefresh() throws {
        let root = realTemporaryDirectory.appendingPathComponent("mfe-big-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let big = root.appendingPathComponent("big")
        for i in 0..<400 {
            try FileManager.default.createDirectory(at: big.appendingPathComponent("d\(i)"), withIntermediateDirectories: true)
        }
        let config = IndexConfiguration(roots: [root.path], hasFullDiskAccess: true)
        let idx = IndexBuilder.build(configuration: config)!
        var changed: [(path: String, recursive: Bool)] = []
        for i in stride(from: 0, to: 400, by: 7) {
            let d = big.appendingPathComponent("d\(i)")
            try Data().write(to: d.appendingPathComponent("added-\(i).txt"))
            changed.append((d.path, false))
        }
        try FileManager.default.removeItem(at: big.appendingPathComponent("d1"))
        try FileManager.default.createDirectory(at: big.appendingPathComponent("fresh/inner"), withIntermediateDirectories: true)
        try Data().write(to: big.appendingPathComponent("fresh/inner/deep.txt"))
        changed.append((big.path, false))
        idx.refresh(directories: changed, configuration: config)
        #expect(names(SearchEngine.search("added", options: SearchOptions(), in: idx)).count == changed.count - 1)
        #expect(names(SearchEngine.search("deep", options: SearchOptions(), in: idx)) == ["deep.txt"])
        #expect(idx.lookup(path: big.appendingPathComponent("d1").path).map { idx.info($0).isDeleted } ?? true)
    }

    /// Two folders whose names differ only in width are kept apart.
    @Test func lookAlikeFoldersStaySeparate() throws {
        let t = try TempTree()
        let a = t.root.appendingPathComponent("doc"), b = t.root.appendingPathComponent("ＤＯＣ")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        guard (try? FileManager.default.contentsOfDirectory(atPath: t.path))?.contains("ＤＯＣ") == true else { return }
        let config = IndexConfiguration(roots: [t.path], hasFullDiskAccess: true)
        let idx = IndexBuilder.build(configuration: config)!
        try Data().write(to: a.appendingPathComponent("x.txt"))
        try Data().write(to: b.appendingPathComponent("y.txt"))
        for order in [[b.path, a.path], [a.path, b.path]] {
            idx.refresh(directories: order.map { ($0, false) }, configuration: config)
        }
        let x = SearchEngine.search("x.txt", options: SearchOptions(), in: idx)!
        let y = SearchEngine.search("y.txt", options: SearchOptions(), in: idx)!
        #expect(x.paths(limit: 5) == [a.appendingPathComponent("x.txt").path])
        #expect(y.paths(limit: 5) == [b.appendingPathComponent("y.txt").path])
    }

    /// Listing never follows a symlink inside the path, and very deep
    /// folders (past the 1 KB path limit) can still be listed.
    @Test func listingPaths() throws {
        let root = realTemporaryDirectory.appendingPathComponent("mfe-paths-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("real/inner"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("real"))
        var listing = cfs_listing()
        cfs_listing_init(&listing)
        defer { cfs_listing_free(&listing) }
        #expect(root.appendingPathComponent("real/inner").path.withCString { cfs_list_dir($0, &listing) } == 0)
        #expect(root.appendingPathComponent("link/inner").path.withCString { cfs_list_dir($0, &listing) } != 0)

        // Build a folder chain longer than PATH_MAX one level at a time.
        let part = String(repeating: "x", count: 200)
        var fd = open(root.path, O_RDONLY | O_DIRECTORY)
        var path = root.path
        for _ in 0..<7 {
            #expect(mkdirat(fd, part, 0o755) == 0)
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY)
            close(fd)
            fd = next
            path += "/" + part
        }
        #expect(openat(fd, "leaf.txt", O_CREAT | O_WRONLY, 0o644) >= 0)
        close(fd)
        #expect(path.utf8.count > 1024)
        #expect(path.withCString { cfs_list_dir($0, &listing) } == 0)
        #expect(listing.count == 1)
        // Clean up from the inside out (paths are too long for removeItem).
        var dfd = open(root.path, O_RDONLY | O_DIRECTORY)
        var fds = [dfd]
        for _ in 0..<7 {
            dfd = openat(dfd, part, O_RDONLY | O_DIRECTORY)
            fds.append(dfd)
        }
        unlinkat(fds[7], "leaf.txt", 0)
        for k in stride(from: 6, through: 0, by: -1) { unlinkat(fds[k], part, AT_REMOVEDIR) }
        for f in fds { close(f) }
    }

    /// Without Full Disk Access, folders that may show a permission prompt are
    /// left out of the first scan and added by a refresh afterwards.
    @Test func protectedFoldersAreScannedLater() throws {
        let t = try TempTree()
        var config = IndexConfiguration(roots: [t.path], hasFullDiskAccess: false)
        config.home = t.path
        #expect(config.promptProtectedFolders.contains(t.path + "/Documents"))
        #expect(IndexConfiguration(roots: [t.path], hasFullDiskAccess: true).promptProtectedFolders.isEmpty)

        let idx = IndexBuilder.build(configuration: config)!
        #expect(idx.lookup(path: t.path + "/Documents") != nil)
        #expect(idx.isUnlisted(path: t.path + "/Documents"))
        // Its size is unknown until it's listed, not zero.
        #expect(idx.folderTotal(path: t.path + "/Documents")?.complete == false)
        #expect(names(SearchEngine.search("quarterly", options: SearchOptions(), in: idx)).isEmpty)
        #expect(names(SearchEngine.search("beach", options: SearchOptions(), in: idx)) == ["beach.png"])

        // A recursive refresh from above doesn't reach a skipped folder.
        idx.refresh(directories: [(path: t.path, recursive: true)], configuration: config,
                    skipping: [t.path + "/Documents"])
        #expect(idx.isUnlisted(path: t.path + "/Documents"))

        idx.refresh(directories: [(path: t.path + "/Documents", recursive: true)], configuration: config)
        #expect(!idx.isUnlisted(path: t.path + "/Documents"))
        #expect(idx.folderTotal(path: t.path + "/Documents") == FolderTotal(bytes: 3, files: 3, complete: true))
        #expect(names(SearchEngine.search("quarterly", options: SearchOptions(), in: idx)) == ["Quarterly Report.pdf"])
        #expect(names(SearchEngine.search("2024 taxes", options: SearchOptions(), in: idx)) == ["2024 taxes.xlsx"])
    }

    @Test func cloudFoldersRankAsUserFiles() {
        #expect(ScanRules.isUserCloudFolder(parentPath: "/Users/pat/Library", name: "CloudStorage"))
        #expect(ScanRules.isUserCloudFolder(parentPath: "/Users/pat/Library", name: "Mobile Documents"))
        #expect(!ScanRules.isUserCloudFolder(parentPath: "/Library", name: "CloudStorage"))
        #expect(!ScanRules.isUserCloudFolder(parentPath: "/Users/pat/Library", name: "Caches"))
    }

    @Test func refreshAddsAndRemoves() throws {
        let t = try TempTree()
        let config = IndexConfiguration(roots: [t.path], hasFullDiskAccess: true)
        let idx = IndexBuilder.build(configuration: config)!
        let docs = t.root.appendingPathComponent("Documents")
        try Data().write(to: docs.appendingPathComponent("new-notes.txt"))
        try FileManager.default.removeItem(at: docs.appendingPathComponent("report-draft.docx"))
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("Fresh/Deep"), withIntermediateDirectories: true)
        try Data().write(to: docs.appendingPathComponent("Fresh/Deep/inside.txt"))

        idx.refresh(directories: [(docs.path, false)], configuration: config)
        #expect(names(SearchEngine.search("new-notes", options: SearchOptions(), in: idx)) == ["new-notes.txt"])
        #expect(names(SearchEngine.search("report-draft", options: SearchOptions(), in: idx)).isEmpty)
        // New folders are scanned all the way down.
        #expect(names(SearchEngine.search("inside", options: SearchOptions(), in: idx)) == ["inside.txt"])

        // Removing a folder removes everything under it.
        try FileManager.default.removeItem(at: docs.appendingPathComponent("Fresh"))
        idx.refresh(directories: [(docs.path, false)], configuration: config)
        #expect(names(SearchEngine.search("inside", options: SearchOptions(), in: idx)).isEmpty)

        // An event for a folder the index doesn't know yet.
        try FileManager.default.createDirectory(at: t.root.appendingPathComponent("Later/Sub"), withIntermediateDirectories: true)
        try Data().write(to: t.root.appendingPathComponent("Later/Sub/late.txt"))
        idx.refresh(directories: [(t.root.appendingPathComponent("Later/Sub").path, false)], configuration: config)
        #expect(names(SearchEngine.search("late.txt", options: SearchOptions(), in: idx)) == ["late.txt"])
    }

    @Test func saveAndLoad() throws {
        let t = try TempTree()
        let idx = t.build()
        idx.lastEventId = 42
        let dir = realTemporaryDirectory.appendingPathComponent("mfe-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("index.bin")
        let key = SymmetricKey(size: .bits256)
        try IndexStore.save(idx, to: file, key: key)
        // The file must not contain names in the clear, and only you can open it.
        let raw = try Data(contentsOf: file)
        #expect(raw.range(of: Data("beach.png".utf8)) == nil)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int == 0o700)
        // No temporary file is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["index.bin"])
        // A different key can't read it.
        #expect(throws: (any Error).self) { try IndexStore.load(from: file, key: SymmetricKey(size: .bits256)) }
        // Tampering is detected.
        var tampered = raw
        tampered[tampered.count / 2] ^= 0xFF
        try tampered.write(to: file)
        #expect(throws: (any Error).self) { try IndexStore.load(from: file, key: key) }
        try IndexStore.save(idx, to: file, key: key)
        let loaded = try IndexStore.load(from: file, key: key)
        #expect(loaded.lastEventId == 42)
        #expect(loaded.liveCount == idx.liveCount)
        #expect(names(SearchEngine.search("beach", options: SearchOptions(), in: loaded)) == ["beach.png"])
    }

    /// Crafted files fail to load instead of crashing the app.
    @Test func craftedFilesAreRejected() throws {
        let dir = realTemporaryDirectory.appendingPathComponent("mfe-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("index.bin")
        let key = SymmetricKey(size: .bits256)
        // A tiny file whose header claims an enormous size.
        for total in [UInt64.max, 1 << 62, 1 << 46, 0] {
            var d = Data("MFEENC02".utf8) + Data(count: 16)
            withUnsafeBytes(of: UInt32(1)) { d.append(contentsOf: $0) }
            withUnsafeBytes(of: total) { d.append(contentsOf: $0) }
            try d.write(to: file)
            #expect(throws: (any Error).self) { try IndexStore.load(from: file, key: key) }
        }
        // The old plaintext format is refused.
        try Data("MFEIDX03".utf8 + [UInt8](repeating: 0, count: 200)).write(to: file)
        #expect(throws: (any Error).self) { try IndexStore.load(from: file, key: key) }

        // A chunk from another saved file can't be swapped in, even with the
        // same key and the same length.
        let t = try TempTree()
        let idx = t.build()
        let a = dir.appendingPathComponent("a.bin"), b = dir.appendingPathComponent("b.bin")
        try IndexStore.save(idx, to: a, key: key)
        try IndexStore.save(idx, to: b, key: key)
        let da = try Data(contentsOf: a), db = try Data(contentsOf: b)
        #expect(da.count == db.count)
        let headerSize = 8 + 16 + 4 + 8
        let spliced = da.prefix(headerSize) + db.dropFirst(headerSize)
        try spliced.write(to: file)
        #expect(throws: (any Error).self) { try IndexStore.load(from: file, key: key) }

        // A decrypted index with a bad offset or a parent cycle is refused.
        var plain = IndexStore.makeHeader(idx)
        let entryStart = plain.count
        idx.lock.read {
            plain.append(UnsafeBufferPointer(start: UnsafeRawPointer(idx.entries.base).assumingMemoryBound(to: UInt8.self),
                                             count: idx.entries.byteCount))
            plain.append(UnsafeBufferPointer(start: idx.names.base, count: idx.names.byteCount))
            plain.append(UnsafeBufferPointer(start: idx.folded.base, count: idx.folded.byteCount))
        }
        #expect((try? IndexStore.parse(plain)) != nil)
        let stride = MemoryLayout<IndexEntry>.stride
        var badOffset = plain
        badOffset.withUnsafeMutableBytes { p in
            var e = p.loadUnaligned(fromByteOffset: entryStart + 5 * stride, as: IndexEntry.self)
            e.nameOff = UInt32.max - 10
            p.storeBytes(of: e, toByteOffset: entryStart + 5 * stride, as: IndexEntry.self)
        }
        #expect(throws: (any Error).self) { try IndexStore.parse(badOffset) }
        var cycle = plain
        cycle.withUnsafeMutableBytes { p in
            var e = p.loadUnaligned(fromByteOffset: entryStart + 3 * stride, as: IndexEntry.self)
            e.parent = 7
            p.storeBytes(of: e, toByteOffset: entryStart + 3 * stride, as: IndexEntry.self)
        }
        #expect(throws: (any Error).self) { try IndexStore.parse(cycle) }
    }

    /// A deleted file's name isn't kept in the index.
    @Test func deletedNamesAreCleared() throws {
        let t = try TempTree()
        let config = IndexConfiguration(roots: [t.path], hasFullDiskAccess: true)
        let idx = IndexBuilder.build(configuration: config)!
        try FileManager.default.removeItem(at: t.root.appendingPathComponent("Pictures/vacation"))
        idx.refresh(directories: [(t.path + "/Pictures", false)], configuration: config)
        #expect(names(SearchEngine.search("beach", options: SearchOptions(), in: idx)).isEmpty)
        let stored = idx.lock.read { Data(UnsafeBufferPointer(start: idx.names.base, count: idx.names.count)) }
        #expect(stored.range(of: Data("beach.png".utf8)) == nil)
        #expect(stored.range(of: Data("vacation".utf8)) == nil)
    }
}

@Suite struct QueryParserTests {
    /// Quotes after a colon hold a filter value; elsewhere they make a phrase.
    @Test func quotedFilterValues() {
        let q = SearchQuery.parse("in:\"/Users/me/Work Files\" budget")
        #expect(q.scopePath == "/Users/me/Work Files")
        #expect(q.groups.count == 1)
        #expect(SearchQuery.parse("in:\u{201C}/tmp/a b\u{201D}").scopePath == "/tmp/a b")
        let phrase = SearchQuery.parse("\"annual report\" in:/tmp")
        #expect(phrase.scopePath == "/tmp")
        #expect(phrase.groups.count == 1)
        #expect(SearchQuery.tokenize("\"annual report\"").map(\.quoted) == [true])
        #expect(SearchQuery.tokenize("ext:\"pdf\" x").map(\.text) == ["ext:pdf", "x"])
    }

    @Test func sizeParsing() {
        #expect(SearchQuery.parseSize(">10mb") == (10 * 1024 * 1024 + 1)...UInt64.max)
        #expect(SearchQuery.parseSize("1kb..2kb") == 1024...2048)
        #expect(SearchQuery.parseSize("empty") == 0...0)
        #expect(SearchQuery.parseSize("banana") == nil)
    }

    @Test func dateParsing() {
        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        let r = SearchQuery.parseDate("2026-12-01..2026-12-31", now: now, calendar: cal)!
        #expect(r.contains(SearchQuery.secs(now)))
        #expect(SearchQuery.parseDate("today", now: now, calendar: cal)!.contains(SearchQuery.secs(now)))
        #expect(!SearchQuery.parseDate("yesterday", now: now, calendar: cal)!.contains(SearchQuery.secs(now)))
        #expect(SearchQuery.parseDate("7d", now: now, calendar: cal)!.contains(SearchQuery.secs(now) - 86400))
    }

    /// Inputs that used to crash the app as they were typed.
    @Test func oddInputsDontCrash() {
        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        let forward = SearchQuery.parseDate("2024..2025", now: now, calendar: cal)
        #expect(forward != nil)
        #expect(SearchQuery.parseDate("2025..2024", now: now, calendar: cal) == forward)
        #expect(SearchQuery.parseDate("2024..2", now: now, calendar: cal) != nil)
        #expect(SearchQuery.parseDate("today..yesterday", now: now, calendar: cal) != nil)
        _ = SearchQuery.parseDate("300000000000y", now: now, calendar: cal)
        #expect(SearchQuery.parseBytes("99999999999999999999") == UInt64.max)
        #expect(SearchQuery.parseBytes("16777216t") == UInt64.max)
        #expect(SearchQuery.parseSize(">99999999999999999999") == UInt64.max...UInt64.max)
        for text in ["dm:2024..2", "dm:2025..2024", "dm:300000000000y", "size:99999999999999999999",
                     "size:16777216t", "dm:<0001", String(repeating: "a|", count: 5000)] {
            _ = SearchQuery.parse(text, now: now, calendar: cal)
        }
    }
}

@Suite struct CopierTests {
    func tree() throws -> URL {
        let root = realTemporaryDirectory.appendingPathComponent("mfe-copy-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("src/sub/deeper"), withIntermediateDirectories: true)
        try Data(count: 1000).write(to: root.appendingPathComponent("src/a.bin"))
        try Data(count: 2000).write(to: root.appendingPathComponent("src/sub/b.bin"))
        try Data(count: 3000).write(to: root.appendingPathComponent("src/sub/deeper/c.bin"))
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("src/link").path, withDestinationPath: "/etc/hosts")
        return root
    }

    @Test func copiesEverythingAndCounts() throws {
        let root = try tree()
        defer { try? FileManager.default.removeItem(at: root) }
        var reported: UInt64 = 0
        let copier = FileCopier { reported = $0 }
        let src = root.appendingPathComponent("src").path, dst = root.appendingPathComponent("dst").path
        #expect(FileCopier.totalSize(of: src) == 6000)
        #expect(try copier.copy(src, to: dst) == .complete)
        #expect(copier.bytesDone == 6000)
        #expect(reported == 6000)
        #expect(FileManager.default.contents(atPath: dst + "/sub/deeper/c.bin")?.count == 3000)
        // Links are copied as links.
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: dst + "/link") == "/etc/hosts")
        // A destination that exists is refused.
        #expect(throws: (any Error).self) { try copier.copy(src, to: dst) }
        // A single file counts too.
        let one = FileCopier()
        #expect(try one.copy(src + "/a.bin", to: root.appendingPathComponent("one.bin").path) == .complete)
        #expect(one.bytesDone == 1000)
    }

    @Test func skipsWhatItCantRead() throws {
        let root = try tree()
        let bad = root.appendingPathComponent("src/sub/b.bin").path
        chmod(bad, 0)
        defer { chmod(bad, 0o644); try? FileManager.default.removeItem(at: root) }
        let copier = FileCopier()
        let dst = root.appendingPathComponent("dst").path
        #expect(try copier.copy(root.appendingPathComponent("src").path, to: dst) == .partial)
        #expect(copier.skipped.map(\.path) == [bad])
        #expect(!FileManager.default.fileExists(atPath: dst + "/sub/b.bin"))
        #expect(FileManager.default.contents(atPath: dst + "/sub/deeper/c.bin")?.count == 3000)
        // A single file it can't read fails and leaves nothing.
        #expect(throws: (any Error).self) { try FileCopier().copy(bad, to: root.appendingPathComponent("x.bin").path) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("x.bin").path))
    }

    @Test func stopLeavesNothing() throws {
        let root = try tree()
        defer { try? FileManager.default.removeItem(at: root) }
        let flag = CancellationFlag()
        flag.cancel()
        let dst = root.appendingPathComponent("dst").path
        #expect(try FileCopier(cancel: flag).copy(root.appendingPathComponent("src").path, to: dst) == .stopped)
        #expect(!FileManager.default.fileExists(atPath: dst))
    }
}

