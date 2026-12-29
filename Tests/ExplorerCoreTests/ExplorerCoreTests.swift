import CFileScan
import CryptoKit
import Foundation
import os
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


@Suite struct BatchRenameTests {
    func names(_ rules: [BatchRename.Rule], _ items: [String], includeExtension: Bool = false) throws -> [String] {
        try BatchRename(rules: rules, includeExtension: includeExtension)
            .newNames(for: items.map { BatchRename.Item(name: $0, isFolder: !$0.contains(".") && $0.hasPrefix("dir")) })
    }

    @Test func replace() throws {
        #expect(try names([.replace(find: "img", with: "Photo", matchCase: false, pattern: false)], ["IMG_1.jpg", "img_2.JPG"])
                == ["Photo_1.jpg", "Photo_2.JPG"])
        #expect(try names([.replace(find: "img", with: "Photo", matchCase: true, pattern: false)], ["IMG_1.jpg", "img_2.jpg"])
                == ["IMG_1.jpg", "Photo_2.jpg"])
        #expect(try names([.replace(find: #"IMG_(\d+)"#, with: "Photo $1", matchCase: false, pattern: true)], ["img_0042.jpg"])
                == ["Photo 0042.jpg"])
        #expect(throws: BatchRename.RuleError.badPattern("(")) {
            try names([.replace(find: "(", with: "", matchCase: false, pattern: true)], ["a.txt"])
        }
        // An empty search changes nothing.
        #expect(try names([.replace(find: "", with: "x", matchCase: false, pattern: false)], ["a.txt"]) == ["a.txt"])
    }

    @Test func patterns() throws {
        func re(_ find: String, _ with: String, _ name: String, matchCase: Bool = false) throws -> String {
            try names([.replace(find: find, with: with, matchCase: matchCase, pattern: true)], [name], includeExtension: true)[0]
        }
        #expect(try re(#"(\d+)-(\d+)"#, "$2-$1", "12-34.txt") == "34-12.txt")
        #expect(try re("^a", "X", "aaa") == "Xaa")
        #expect(try re("a", "b", "AaA") == "bbb")
        #expect(try re("a", "b", "AaA", matchCase: true) == "AbA")
        #expect(try re("x*", "-", "ab") == "-a-b-")
        #expect(try re("é", "e", "café") == "cafe")
        #expect(try re("o", #"\$1"#, "foo") == "f$1$1")
        // Back-references are refused, so no pattern can make it backtrack.
        #expect(throws: BatchRename.RuleError.badPattern(#"(a)\1"#)) { try re(#"(a)\1"#, "", "aa") }
        let start = Date()
        _ = try re(#"(\w+)+x"#, "", String(repeating: "a", count: 40))
        #expect(Date().timeIntervalSince(start) < 1, "a pattern that backtracks elsewhere stays quick")
    }

    @Test func extensionsStayUnlessAsked() throws {
        #expect(try names([.addText(" v2", .after)], ["report.pdf", ".hidden", "archive.tar.gz", "noext"])
                == ["report v2.pdf", ".hidden v2", "archive.tar v2.gz", "noext v2"])
        #expect(try names([.addText(" v2", .after)], ["report.pdf"], includeExtension: true) == ["report.pdf v2"])
        // A folder's name is never split at a dot.
        let folder = try BatchRename(rules: [.addText("!", .after)])
            .newNames(for: [BatchRename.Item(name: "my.project", isFolder: true)])
        #expect(folder == ["my.project!"])
    }

    @Test func numbersFormatsAndDates() throws {
        #expect(try names([.number(start: 1, step: 1, digits: 3, .after, separator: " ")], ["a.txt", "b.txt"])
                == ["a 001.txt", "b 002.txt"])
        #expect(try names([.number(start: 10, step: 5, digits: 1, .before, separator: "-")], ["a", "b", "c"])
                == ["10-a", "15-b", "20-c"])
        #expect(try names([.format(text: "Photo", start: 1, digits: 2, separator: "-")], ["x.jpg", "y.jpg"])
                == ["Photo-01.jpg", "Photo-02.jpg"])
        let day = ISO8601DateFormatter().date(from: "2024-03-15T12:00:00Z")!
        let dated = try BatchRename(rules: [.addDate(.created, format: "yyyy-MM-dd", .before, separator: " ")])
            .newNames(for: [BatchRename.Item(name: "trip.jpg", isFolder: false, created: day, modified: nil),
                            BatchRename.Item(name: "nodate.jpg", isFolder: false)], timeZone: TimeZone(identifier: "UTC")!)
        #expect(dated == ["2024-03-15 trip.jpg", "nodate.jpg"])
    }

    @Test func caseAndRemove() throws {
        #expect(try names([.changeCase(.title)], ["hello world.txt"]) == ["Hello World.txt"])
        #expect(try names([.changeCase(.sentence)], ["HELLO WORLD.TXT"]) == ["Hello world.TXT"])
        #expect(try names([.changeCase(.upper)], ["déjà vu.txt"]) == ["DÉJÀ VU.txt"])
        #expect(try names([.remove(first: 2, last: 1)], ["ab-name-x.txt"]) == ["-name-.txt"])
        #expect(try names([.remove(first: 50, last: 50)], ["short.txt"]) == [".txt"])
        // Rules run in order.
        #expect(try names([.replace(find: " ", with: "_", matchCase: false, pattern: false),
                           .number(start: 1, step: 1, digits: 2, .after, separator: "_")], ["my file.txt"])
                == ["my_file_01.txt"])
    }

    @Test func problems() {
        let old = ["a.txt", "b.txt", "c.txt", "d.txt", "e.txt", "f.txt", "g.txt", "h.txt"]
        let new = ["", "x/y.txt", String(repeating: "é", count: 128) + ".txt", "same.txt", "SAME.txt", "taken.txt", "G.txt", "ok.txt"]
        let p = BatchRename.problems(newNames: new, oldNames: old, folders: Array(repeating: "/f", count: 8)) { _, name in
            ["taken.txt", "g.txt"].contains(name.lowercased())
        }
        #expect(p == [.empty, .badCharacter, .tooLong, .duplicate, .duplicate, .taken, nil, nil])
        // The same new name in different folders is fine.
        #expect(BatchRename.problems(newNames: ["x", "x"], oldNames: ["a", "b"], folders: ["/1", "/2"]) { _, _ in false } == [nil, nil])
        #expect(BatchRename.problems(newNames: [".", "a:b"], oldNames: ["a", "b"], folders: ["/1", "/1"]) { _, _ in false }
                == [.badCharacter, .badCharacter])
        // A name that would start with a dot hides the item; one that already did is fine.
        #expect(BatchRename.problems(newNames: [".txt", ".env.bak"], oldNames: ["abc.txt", ".env"], folders: ["/1", "/1"]) { _, _ in false }
                == [.hidden, nil])
        // The limit is the file system's: 255 UTF-16 units, with accents as separate marks.
        #expect(!BatchRename.isTooLong(String(repeating: "漢", count: 120)))
        #expect(BatchRename.isTooLong(String(repeating: "ǖ", count: 100)))
        #expect(!BatchRename.isTooLong(String(repeating: "a", count: 255)) && BatchRename.isTooLong(String(repeating: "a", count: 256)))
    }

    @Test func renamingOnDisk() throws {
        let dir = realTemporaryDirectory.appendingPathComponent("mfe-rename-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func write(_ name: String) throws { try Data(name.utf8).write(to: dir.appendingPathComponent(name)) }
        func read(_ name: String) -> String? { fm.contents(atPath: dir.appendingPathComponent(name).path).map { String(decoding: $0, as: UTF8.self) } }
        for n in ["a.txt", "b.txt", "report.txt", "sub/c.txt"] { try write(n) }
        let u = { (n: String) in dir.appendingPathComponent(n) }

        // A swap and a case-only change in one go.
        let pairs = try BatchRename.perform([u("a.txt"), u("b.txt"), u("report.txt")], to: ["b.txt", "a.txt", "Report.txt"])
        #expect(pairs.count == 3)
        #expect(read("a.txt") == "b.txt" && read("b.txt") == "a.txt")
        #expect(try fm.contentsOfDirectory(atPath: dir.path).contains("Report.txt"))

        // If one new name is taken, nothing is renamed.
        try write("taken.txt")
        #expect(throws: (any Error).self) {
            try BatchRename.perform([u("a.txt"), u("sub/c.txt"), u("b.txt")], to: ["first.txt", "second.txt", "taken.txt"])
        }
        #expect(read("a.txt") == "b.txt" && read("b.txt") == "a.txt" && read("sub/c.txt") == "sub/c.txt")
        #expect(read("first.txt") == nil && read("sub/second.txt") == nil && read("taken.txt") == "taken.txt")
        #expect(try fm.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasPrefix(".mfe-rename") })
        // Unchanged names are skipped.
        #expect(try BatchRename.perform([u("a.txt")], to: ["a.txt"]).isEmpty)

        // A cycle of three.
        for n in ["x1", "x2", "x3"] { try write(n) }
        try BatchRename.perform([u("x1"), u("x2"), u("x3")], to: ["x2", "x3", "x1"])
        #expect(read("x2") == "x1" && read("x3") == "x2" && read("x1") == "x3")
        #expect(try fm.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasPrefix(".mfe-rename") })

        // A folder and something inside it, renamed together.
        try fm.createDirectory(at: u("box"), withIntermediateDirectories: true)
        try write("box/inner.txt")
        let moved = try BatchRename.perform([u("box"), u("box/inner.txt")], to: ["crate", "item.txt"])
        #expect(read("crate/item.txt") == "box/inner.txt" && read("box/inner.txt") == nil)
        #expect(moved.first { $0.from.lastPathComponent == "inner.txt" }?.to.path == u("crate/item.txt").path)
        // And back, as Undo does it.
        try BatchRename.perform(moved.map(\.to), to: moved.map { $0.from.lastPathComponent })
        #expect(read("box/inner.txt") == "box/inner.txt")
        // Unchanged items inside a renamed folder are found at their new place.
        #expect(BatchRename.relocated(u("box/other.txt"), by: [(u("box"), u("crate"))]).path == u("crate/other.txt").path)
    }

    @Test func aCutOffRenameCanBePutBack() throws {
        let b = try SafeFileTests.Box()
        let folder = URL(fileURLWithPath: b.p("Renames")), key = SymmetricKey(size: .bits256)
        let u = { (n: String) in URL(fileURLWithPath: b.p(n)) }
        for n in ["a", "b", "c", "taken", "outside/x"] { try b.write(n) }
        // A finished batch, and one that's put back, leave no journal.
        try BatchRename.perform([u("a"), u("b")], to: ["b", "a"], journal: BatchRename.newJournal(key: key, folder: folder))
        #expect(throws: (any Error).self) {
            try BatchRename.perform([u("a"), u("c")], to: ["z", "taken"], journal: BatchRename.newJournal(key: key, folder: folder))
        }
        #expect(b.read("a") == "b" && !SafeFile.exists(b.p("z")))
        #expect(BatchRename.interrupted(key: key, folder: folder).isEmpty)

        func cutOff(_ pairs: [(String, String)], key: SymmetricKey) throws -> URL {
            let j = BatchRename.newJournal(key: key, folder: folder)!
            for (from, to) in pairs { try SafeFile.move(b.p(from), to: b.p(to), j) }
            return j.url
        }
        // Cut off half-way: offered, and nothing happens until it's agreed to.
        _ = try cutOff([("c", "d")], key: key)
        let cut = BatchRename.interrupted(key: key, folder: folder)
        #expect(cut.map(\.count) == [1] && b.read("d") == "c")
        #expect(BatchRename.putBack(cut[0]).restored == 1 && b.read("c") == "c")
        #expect(BatchRename.interrupted(key: key, folder: folder).isEmpty)
        // An old name that's taken since is never overwritten.
        _ = try cutOff([("c", "d")], key: key)
        let again = BatchRename.interrupted(key: key, folder: folder)
        try b.write("c", "new")
        #expect(BatchRename.putBack(again[0]).left == [b.p("d")] && b.read("c") == "new" && b.read("d") == "c")

        // A finished swap, and a file and its folder, go all the way back.
        try b.write("s1"); try b.write("s2"); try b.write("box/in")
        _ = try cutOff([("s1", ".mfe-rename-1-s1"), ("s2", "s1"), (".mfe-rename-1-s1", "s2"), ("box/in", "box/in2"), ("box", "crate")], key: key)
        let swap = BatchRename.interrupted(key: key, folder: folder)
        #expect(Set(swap[0].names) == ["s1", "s2", "crate"])
        #expect(BatchRename.putBack(swap[0]).left.isEmpty)
        #expect(b.read("s1") == "s1" && b.read("s2") == "s2" && b.read("box/in") == "box/in" && !b.all.contains { $0.contains(".mfe-rename") })
        for n in ["s1", "s2", "box/in"] { unlink(b.p(n)) }

        // The drive has another number since: still the same item. Without
        // the drive's ID, it can't be told, so the journal is kept.
        try b.write("r1")
        let later = BatchRename.newJournal(key: key, folder: folder)!.url
        do {
            let j = BatchRename.newJournal(key: key, folder: folder)!
            unlink(later.path)
            var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(SafeFile.identity(b.p("r1"))!)) as? [String: Any])
            json["dev"] = 12345
            let id = try JSONDecoder().decode(SafeFile.Identity.self, from: JSONSerialization.data(withJSONObject: json))
            try j.note(from: b.p("r1"), to: b.p("r2"), id: id)
            rename(b.p("r1"), b.p("r2"))
        }
        let renumbered = BatchRename.interrupted(key: key, folder: folder)
        #expect(renumbered.map(\.count) == [1] && BatchRename.putBack(renumbered[0]).restored == 1 && b.read("r1") == "r1")
        // One of its drives isn't connected: that part is kept for later.
        try b.write("here/a"); try b.write("there/a")
        _ = try cutOff([("here/a", "here/b"), ("there/a", "there/b")], key: key)
        rename(b.p("there"), b.p("unplugged"))
        var part = BatchRename.interrupted(key: key, folder: folder)
        #expect(BatchRename.putBack(part[0]).restored == 1 && b.read("here/a") != nil)
        rename(b.p("unplugged"), b.p("there"))
        part = BatchRename.interrupted(key: key, folder: folder)
        #expect(part.map(\.count) == [1] && BatchRename.putBack(part[0]).restored == 1 && b.read("there/a") != nil)

        // Made by another program, changed, renamed or cut about: not used.
        _ = try cutOff([("d", "e")], key: SymmetricKey(size: .bits256))
        #expect(BatchRename.interrupted(key: key, folder: folder).isEmpty && b.read("e") == "c")
        let plain = #"{"from":"\#(b.p("stolen"))","to":"\#(b.p("outside/x"))"}"# + "\n"
        try b.write("Renames/forged.journal", plain)
        #expect(BatchRename.interrupted(key: key, folder: folder).isEmpty && b.read("outside/x") != nil)
        for change in 0..<3 {
            try b.write("p", "p"); try b.write("q", "q")
            let j = try cutOff([("p", "p2"), ("q", "q2")], key: key)
            var lines = try String(contentsOf: j, encoding: .utf8).split(separator: "\n").map(String.init)
            unlink(j.path)
            var at = j.path
            switch change {
            case 0: lines.swapAt(0, 1)
            case 1: lines.removeFirst()
            default: at = b.p("Renames/other.journal")
            }
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: at))
            #expect(BatchRename.interrupted(key: key, folder: folder).isEmpty, "change \(change)")
            unlink(b.p("p2")); unlink(b.p("q2"))
        }
        // Even a genuine one can't move anything to another folder, or
        // touch an item that only has the same name.
        _ = try cutOff([("outside/x", "y")], key: key)
        #expect(BatchRename.interrupted(key: key, folder: folder).isEmpty && b.read("y") != nil)
        _ = try cutOff([("e", "f")], key: key)
        unlink(b.p("f")); try b.write("f", "another")
        #expect(BatchRename.interrupted(key: key, folder: folder).isEmpty && b.read("f") == "another")
        // One still running is left alone.
        let live = BatchRename.newJournal(key: key, folder: folder)!
        try SafeFile.move(b.p("f"), to: b.p("g"), live)
        #expect(BatchRename.interrupted(key: key, folder: folder).isEmpty && SafeFile.exists(live.url.path))
    }
}


@Suite struct PaletteTests {
    @Test func foldingAndWords() {
        #expect(Palette.fold("Résumé") == "resume")
        #expect(Palette.fold("ＦＯＯ") == "foo")
        #expect(Palette.words("  Sort  \"By\" ") == ["sort", "by"])
        #expect(Palette.words("   ").isEmpty)
    }

    @Test func commandScores() throws {
        let start = try #require(Palette.score(["sort"], title: "Sort By", context: "View"))
        let word = try #require(Palette.score(["by"], title: "Sort By", context: "View"))
        let inside = try #require(Palette.score(["ort"], title: "Sort By", context: "View"))
        let menu = try #require(Palette.score(["view"], title: "Sort By", context: "View"))
        #expect(start > word && word > inside && inside > menu)
        #expect(Palette.score(["zzz"], title: "Sort By", context: "View") == nil)
        // Every word has to match somewhere.
        #expect(Palette.score(["sort", "zzz"], title: "Sort By", context: "View") == nil)
        #expect(Palette.score(["larger", "view"], title: "Larger Icons", context: "View") != nil)
        // Shorter titles win ties.
        #expect(Palette.score(["copy"], title: "Copy")! > Palette.score(["copy"], title: "Copy as Path")!)
        // Japanese has no spaces between words: a match anywhere counts as a word start.
        #expect(Palette.score(["フォルダ"], title: "新規フォルダ")! > 1000)
        #expect(Palette.score(["resume"], title: "Résumé Drafts") != nil)
        #expect(Palette.score([], title: "Anything") == 0)
    }

    @Test func folderRanking() {
        let found: [(name: String, path: String)] = [
            ("old projects", "/Users/a/old projects"),
            ("Projects", "/Users/a/backup/2020/Projects"),
            ("projects-site", "/Users/a/Sites/projects-site"),
            ("Projects", "/Users/a/Projects"),
            ("Projects", "/Users/a/Projects"),
        ]
        let ranked = Palette.rankFolders(found, query: "projects", limit: 10)
        // Exact names first, nearer the top first; then names that start
        // with it; then the rest in the index's order. No repeats.
        #expect(ranked == ["/Users/a/Projects", "/Users/a/backup/2020/Projects", "/Users/a/Sites/projects-site",
                           "/Users/a/old projects"])
        #expect(Palette.rankFolders(found, query: "projects", limit: 2).count == 2)
        // Spaces and punctuation don't count.
        let joined = Palette.rankFolders([("Mac file explorer notes", "/a/b/c/Mac file explorer notes"),
                                          ("mac-file-explorer", "/a/mac-file-explorer")],
                                         query: "mac file explorer", limit: 5)
        #expect(joined.first == "/a/mac-file-explorer")
    }

    @Test func folderQueryKeepsFiltersAsText() throws {
        let q = try #require(Palette.folderQuery("in:/tmp size:huge plans"))
        let parsed = SearchQuery.parse(q)
        #expect(parsed.scopePath == nil && parsed.warnings.isEmpty)
        #expect(Palette.folderQuery("  ") == nil)

        let t = try TempTree()
        let idx = t.build()
        let r = SearchEngine.search(try #require(Palette.folderQuery("mac file")), options: SearchOptions(), in: idx)
        #expect(names(r) == ["mac-file-explorer"])
        let none = SearchEngine.search(try #require(Palette.folderQuery("report")), options: SearchOptions(), in: idx)
        #expect(names(none).isEmpty, "files are not folders")
        // An app is a package, not a folder to go into.
        #expect(names(SearchEngine.search(try #require(Palette.folderQuery("tool")), options: SearchOptions(), in: idx)).isEmpty)
    }

    @Test func typedPaths() {
        #expect(Palette.typedPath("~", home: "/Users/a") == "/Users/a")
        #expect(Palette.typedPath(" ~/Pro ", home: "/Users/a") == "/Users/a/Pro")
        #expect(Palette.typedPath("/Volumes", home: "/Users/a") == "/Volumes")
        #expect(Palette.typedPath("~bob", home: "/Users/a") == nil)
        #expect(Palette.typedPath("projects", home: "/Users/a") == nil)
    }

    @Test func shortcutLabels() {
        #expect(Palette.shortcutLabel(key: "r", option: true, command: true) == "⌥⌘R")
        #expect(Palette.shortcutLabel(key: "\r", shift: true, command: true) == "⇧⌘↩")
        #expect(Palette.shortcutLabel(key: "D", command: true) == "⇧⌘D")
        #expect(Palette.shortcutLabel(key: "\u{F700}", command: true) == "⌘↑")
        #expect(Palette.shortcutLabel(key: "\u{8}", shift: true, command: true) == "⇧⌘⌫")
        #expect(Palette.shortcutLabel(key: "=", command: true) == "⌘=")
        #expect(Palette.shortcutLabel(key: "\u{F708}", control: true) == "⌃F5")
        #expect(Palette.shortcutLabel(key: "") == "")
    }
}

@Suite struct TagTests {
    @Test func parsingTheAttribute() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["Red\n6", "Work", "Blue\n4", "Odd\nx", "Work\n2", "", "Big\n99"],
                                                      format: .binary, options: 0)
        let tags = FinderTags.parse(data)
        #expect(tags.map(\.name) == ["Red", "Work", "Blue", "Odd", "Big"])
        #expect(tags.map(\.color) == [6, 0, 4, 0, 0])
        #expect(FinderTags.parse(Data("not a plist".utf8)).isEmpty)
        #expect(FinderTags.parse(try PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .binary, options: 0)).isEmpty)
    }

    @Test func writingAndReading() throws {
        let dir = realTemporaryDirectory.appendingPathComponent("mfe-tags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        #expect(FinderTags.read(path: file.path).isEmpty)
        try FinderTags.write([FinderTag(name: "Work", color: 0), FinderTag(name: " Red ", color: 6),
                              FinderTag(name: "work", color: 2), FinderTag(name: "", color: 0),
                              FinderTag(name: "Two\nLines", color: 3)], path: file.path)
        #expect(FinderTags.read(path: file.path) == [FinderTag(name: "Work", color: 0), FinderTag(name: "Red", color: 6),
                                                     FinderTag(name: "Two Lines", color: 3)])
        // Finder reads the same thing.
        let names = try file.resourceValues(forKeys: [.tagNamesKey]).tagNames
        #expect(names == ["Work", "Red", "Two Lines"])
        try FinderTags.write([], path: file.path)
        #expect(FinderTags.read(path: file.path).isEmpty)
        try FinderTags.write([], path: file.path)  // none to remove is fine
        // A link's own tags, never its target's, for reading and writing.
        try FinderTags.write([FinderTag(name: "Target", color: 4)], path: file.path)
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(FinderTags.read(path: link.path).isEmpty)
        try FinderTags.write([FinderTag(name: "Link", color: 0)], path: link.path)
        #expect(FinderTags.read(path: link.path).map(\.name) == ["Link"])
        #expect(FinderTags.read(path: file.path) == [FinderTag(name: "Target", color: 4)])
        try FinderTags.write([], path: link.path)
        #expect(FinderTags.read(path: file.path) == [FinderTag(name: "Target", color: 4)])
        #expect(FinderTags.read(path: dir.appendingPathComponent("missing").path).isEmpty)
        #expect(throws: (any Error).self) {
            try FinderTags.write([FinderTag(name: "x", color: 0)], path: dir.appendingPathComponent("missing").path)
        }
    }

    @Test func matchingNames() {
        #expect(FinderTags.matches("work", "Work"))
        #expect(FinderTags.matches("cafe", "Café"))
        #expect(!FinderTags.matches("work", "Workshop"))
        #expect(FinderTags.matches("work*", "Workshop"))
        #expect(FinderTags.matches("?ed", "Red"))
        #expect(FinderTags.matches("*o*", "Blue Note") && !FinderTags.matches("?", "ab"))
        // Only * and ? are special; a backslash makes them plain.
        #expect(FinderTags.matches("[a]", "[A]") && !FinderTags.matches("[a]", "a"))
        #expect(FinderTags.matches(FinderTags.literal("a*b"), "A*B") && !FinderTags.matches(FinderTags.literal("a*b"), "axxb"))
        #expect(FinderTags.matches(FinderTags.literal("q?"), "Q?") && !FinderTags.matches(FinderTags.literal("q?"), "QA"))
        // Spotlight reads ? as plain text, so it's asked with * and the answer filtered.
        #expect(FinderTags.spotlightPattern("?ed") == "*ed")
        #expect(FinderTags.spotlightPattern(FinderTags.literal("a*b?")) == "a*b*")
        #expect(FinderTags.escape("say \"hi\" \\") == "say \\\"hi\\\" \\\\")
    }

    @Test func parsingTagWords() {
        let q = SearchQuery.parse("tag:Red;Work report -tag:\"Old Stuff\" tag:red")
        #expect(q.tagPatterns == ["red", "work", "old stuff"])
        #expect(q.warnings.isEmpty)
        #expect(SearchQuery.parse("tag:").warnings == [.tagNeedsName])
        #expect(SearchQuery.parse("tags:").tagPatterns.isEmpty)
        // A quoted name is one name, as it is.
        #expect(SearchQuery.parse("tag:\"Q1, 2024\"").tagPatterns == ["q1, 2024"])
        #expect(SearchQuery.parse("tag:\"Draft*\"").tagPatterns == [FinderTags.literal("draft*")])
        // A quote mark inside the quotes is written \".
        #expect(SearchQuery.parse(#"tag:"Say \"hi\"" report"#).tagPatterns == [FinderTags.literal(#"say "hi""#)])
        #expect(SearchQuery.parse(#"tag:"Say \"hi\"" report"#).highlightTerms == ["report"])
    }

    @Test func spotlightLookupStops() {
        // A tag nobody has: whatever Spotlight says (it may be off, as on a
        // build server), the lookup comes back, and at once when cancelled.
        let start = Date()
        let r = FinderTags.paths(matching: ["mfe-no-such-tag-\(UUID().uuidString.prefix(8).lowercased())"])
        #expect(r.paths.values.allSatisfy { $0.isEmpty })
        #expect(Date().timeIntervalSince(start) < FinderTags.lookupTimeout + 2)
        let flag = CancellationFlag()
        flag.cancel()
        let again = Date()
        let c = FinderTags.paths(matching: ["mfe-cancelled-\(UUID().uuidString.prefix(8).lowercased())"], cancel: flag)
        #expect(!c.complete && Date().timeIntervalSince(again) < 2)
    }

    @Test func searchingByTag() throws {
        let t = try TempTree()
        let idx = t.build()
        var opts = SearchOptions()
        let p = { (s: String) in t.root.appendingPathComponent(s).path }
        opts.taggedPaths = [
            "work": [p("Documents/Quarterly Report.pdf"), p("Documents/Taxes"), p("not/in/index.txt")],
            "red": [p("Documents/report-draft.docx"), p("Documents/Quarterly Report.pdf")],
            "wo*": [p("Pictures/IMG_0001.jpg")],
        ]
        func run(_ q: String) -> Set<String> { Set(names(SearchEngine.search(q, options: opts, in: idx))) }
        #expect(run("tag:work") == ["Quarterly Report.pdf", "Taxes"])
        #expect(run("tag:work report") == ["Quarterly Report.pdf"])
        #expect(run("tag:work tag:red") == ["Quarterly Report.pdf"])
        #expect(run("tag:work;red") == ["Quarterly Report.pdf", "Taxes", "report-draft.docx"])
        #expect(run("tag:work | tag:red") == ["Quarterly Report.pdf", "Taxes", "report-draft.docx"])
        #expect(run("report -tag:work") == ["report-draft.docx"])
        #expect(run("tag:wo*") == ["IMG_0001.jpg"])
        #expect(run("tag:nothing").isEmpty)
        #expect(run("tag:work in:\(p("Documents/Taxes"))") == [])
        #expect(run("tag:work in:\(p("Documents"))") == ["Quarterly Report.pdf", "Taxes"])
        // A folder's tag doesn't spread to what's inside it.
        #expect(!run("tag:work").contains("2024 taxes.xlsx"))
    }
}

/// Nothing may ever be replaced, emptied or deleted by accident.
@Suite(.serialized) struct SafeFileTests {
    /// A scratch folder that's removed afterwards, whatever is locked in it.
    final class Box {
        let path: String
        init() throws {
            path = realTemporaryDirectory.appendingPathComponent("mfe-safe-\(UUID().uuidString)").path
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        deinit {
            if let e = FileManager.default.enumerator(atPath: path) {
                for case let r as String in e { lchflags(path + "/" + r, 0); if SafeFile.isFolder(path + "/" + r) { chmod(path + "/" + r, 0o755) } }
            }
            try? FileManager.default.removeItem(atPath: path)
        }
        func p(_ n: String) -> String { path + "/" + n }
        func write(_ n: String, _ text: String? = nil) throws {
            let u = URL(fileURLWithPath: p(n))
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((text ?? n).utf8).write(to: u)
        }
        func read(_ n: String) -> String? { FileManager.default.contents(atPath: p(n)).map { String(decoding: $0, as: UTF8.self) } }
        /// Every name here, hidden ones too.
        var all: [String] { (FileManager.default.enumerator(atPath: path)?.allObjects as? [String] ?? []).sorted() }
    }

    @Test func aMoveNeverReplaces() throws {
        let b = try Box()
        try b.write("a"); try b.write("b"); try b.write("dir/x"); try b.write("full/y")
        try FileManager.default.createSymbolicLink(atPath: b.p("broken"), withDestinationPath: b.p("nowhere"))
        for to in ["b", "dir", "broken"] {
            #expect(throws: POSIXError.self) { try SafeFile.move(b.p("a"), to: b.p(to)) }
        }
        #expect(throws: POSIXError.self) { try SafeFile.move(b.p("dir"), to: b.p("full")) }
        #expect(b.read("a") == "a" && b.read("b") == "b" && b.read("dir/x") == "dir/x" && b.read("full/y") == "full/y")
        #expect(SafeFile.exists(b.p("broken")) && !SafeFile.exists(b.p("nowhere")))
        // Changing only capitals works; two names of one file aren't that.
        try SafeFile.move(b.p("a"), to: b.p("A"))
        #expect(b.all.contains("A") && !b.all.contains("a"))
        link(b.p("b"), b.p("b2"))
        #expect(throws: POSIXError.self) { try SafeFile.move(b.p("b"), to: b.p("b2")) }
        #expect(b.read("b") == "b" && b.read("b2") == "b")
    }

    @Test func aMoveNeverReplacesOnDrivesWithoutExclusiveRename() throws {
        let b = try Box()
        try b.write("a"); try b.write("b"); try b.write("dir/x"); try b.write("full/y")
        try FileManager.default.createDirectory(atPath: b.p("empty"), withIntermediateDirectories: true)
        for (from, to) in [("a", "b"), ("dir", "full"), ("dir", "empty"), ("a", "empty")] {
            #expect(throws: POSIXError.self) { try SafeFile.moveOntoPlaceholder(b.p(from), to: b.p(to)) }
        }
        #expect(b.all == ["a", "b", "dir", "dir/x", "empty", "full", "full/y"])
        try SafeFile.moveOntoPlaceholder(b.p("a"), to: b.p("c"))
        try SafeFile.moveOntoPlaceholder(b.p("dir"), to: b.p("dir2"))
        try SafeFile.moveOntoPlaceholder(b.p("c"), to: b.p("C"))
        #expect(b.read("C") == "a" && b.read("dir2/x") == "dir/x")
        #expect(b.all == ["C", "b", "dir2", "dir2/x", "empty", "full", "full/y"].sorted())
    }

    /// Something else keeps creating the target while items are moved there.
    @Test func aRaceForANameLosesNothing() throws {
        for exclusive in [true, false] {
            let b = try Box()
            let target = b.p("target")
            let stop = CancellationFlag()
            let done = DispatchSemaphore(value: 0)
            let made = OSAllocatedUnfairLock(initialState: 0)
            Thread.detachNewThread {
                while !stop.isCancelled {
                    let fd = open(target, O_CREAT | O_EXCL | O_WRONLY, 0o644)
                    if fd >= 0 { Darwin.write(fd, "theirs", 6); close(fd); made.withLock { $0 += 1 } }
                }
                done.signal()
            }
            var lost = 0, moved = 0, theirs = 0
            let end = Date().addingTimeInterval(0.6)
            while Date() < end {
                try b.write("mine", "mine")
                let ok = (try? exclusive ? SafeFile.move(b.p("mine"), to: target) : SafeFile.moveOntoPlaceholder(b.p("mine"), to: target)) != nil
                if ok { moved += 1 }
                if !ok && b.read("mine") != "mine" { lost += 1 }
                if let t = b.read("target"), t == "theirs" { theirs += 1 }
                unlink(target)
            }
            stop.cancel()
            done.wait()
            #expect(lost == 0 && moved + theirs > 0, "exclusive \(exclusive): moved \(moved), theirs \(theirs)")
        }
    }

    @Test func newFilesNeverEmptyExistingOnes() throws {
        let b = try Box()
        try b.write("note")
        try b.write("real")
        try FileManager.default.createSymbolicLink(atPath: b.p("link"), withDestinationPath: b.p("real"))
        try FileManager.default.createSymbolicLink(atPath: b.p("broken"), withDestinationPath: b.p("made-by-link"))
        for n in ["note", "link", "broken"] { #expect(throws: POSIXError.self) { try SafeFile.createEmptyFile(b.p(n)) } }
        #expect(b.read("note") == "note" && b.read("real") == "real" && !SafeFile.exists(b.p("made-by-link")))
        try SafeFile.createEmptyFile(b.p("new"))
        #expect(b.read("new") == "")
    }

    @Test func aStageRemovesOnlyItself() throws {
        let b = try Box()
        try b.write("keep/file")
        let s = try SafeFile.Stage(in: b.path)
        try Data("x".utf8).write(to: URL(fileURLWithPath: s.item("half")))
        chflags(s.item("half"), UInt32(UF_IMMUTABLE))
        s.remove()
        #expect(b.all == ["keep", "keep/file"])
        // Swapped for a link, or for another folder, it's left alone.
        let t = try SafeFile.Stage(in: b.path)
        rmdir(t.path)
        try FileManager.default.createSymbolicLink(atPath: t.path, withDestinationPath: b.p("keep"))
        t.remove()
        #expect(b.read("keep/file") == "keep/file" && SafeFile.exists(t.path))
        let u = try SafeFile.Stage(in: b.path)
        rmdir(u.path)
        try b.write((u.path as NSString).lastPathComponent + "/theirs")
        u.remove()
        #expect(b.read((u.path as NSString).lastPathComponent + "/theirs") != nil)
    }

    @Test func copiesNeverTouchWhatsThere() throws {
        let b = try Box()
        try b.write("src/one"); try b.write("src/sub/two"); try b.write("there")
        #expect(throws: FileCopier.CopyError.self) { try FileCopier().copy(b.p("src"), to: b.p("there")) }
        #expect(b.read("there") == "there")
        // The name is taken while the copy is being made.
        #expect(throws: (any Error).self) {
            try FileCopier().copy(b.p("src"), into: b.path) { staged, _ in
                try b.write("late", "someone else's")
                try SafeFile.move(staged, to: b.p("late"))
            }
        }
        #expect(b.read("late") == "someone else's")
        #expect(b.all.allSatisfy { !$0.hasPrefix(".mfe-work") }, "nothing left over")
        // A read-only folder and a locked file copy, and stay that way.
        chmod(b.p("src/sub"), 0o555)
        chflags(b.p("src/one"), UInt32(UF_IMMUTABLE))
        #expect(try FileCopier().copy(b.p("src"), into: b.path) { s, _ in _ = try SafeFile.placeCopy(s) { _ in b.p("copy") } } == .complete)
        #expect(b.read("copy/sub/two") == "src/sub/two")
        var st = stat()
        lstat(b.p("copy/sub"), &st)
        #expect(st.st_mode & 0o777 == 0o555)
        for n in ["src/one", "src/sub"] {
            #expect(try FileCopier().copy(b.p(n), into: b.path) { s, _ in _ = try SafeFile.placeCopy(s) { _ in b.p("top-\(n.suffix(3))") } } == .complete)
        }
        lstat(b.p("top-one"), &st)
        #expect(b.read("top-one") == "src/one" && st.st_flags & UInt32(UF_IMMUTABLE) != 0)
        #expect(b.read("top-sub/two") == "src/sub/two")
    }

    @Test func placingTriesTheNextNameInstead() throws {
        let b = try Box()
        try b.write("n0"); try b.write("n1"); try b.write("new")
        #expect(try SafeFile.place(SafeFile.Held(b.p("new"), expected: SafeFile.identity(b.p("new")))) { b.p("n\($0)") } == b.p("n2"))
        #expect(b.read("n0") == "n0" && b.read("n1") == "n1" && b.read("n2") == "new")
    }

    @Test func anOriginalGoesOnlyWhenAllOfItWasCopied() throws {
        func trial(_ expect: String, before: (Box) -> Void = { _ in }, _ meddle: (Box) throws -> Void) throws {
            let b = try Box()
            for f in ["src/a", "src/d/b", "src/d/e/c", "src/.DS_Store"] { try b.write(f) }
            before(b)
            let m = try SafeFile.Manifest(b.p("src"))
            _ = try FileCopier().copy(b.p("src"), to: b.p("copy"))
            try meddle(b)
            do {
                try SafeFile.removeOriginal(m, copiedTo: b.p("copy"))
                #expect(expect == "gone" && !SafeFile.exists(b.p("src")), "\(expect)")
            } catch let e as SafeFile.KeptOriginal {
                switch e {
                case let .changed(what): #expect(expect == "changed", "expected \(expect), but it says \(what) changed")
                case .notCopied: #expect(expect == "not copied")
                case .couldNotRemove: #expect(expect == "could not remove")
                }
                for f in ["src/a", "src/d/b", "src/d/e/c"] where f != "src/d/b" || expect != "changed" { #expect(SafeFile.exists(b.p(f))) }
            }
            for f in ["a", "d/b", "d/e/c"] where expect != "not copied" { #expect(b.read("copy/" + f) == "src/" + f) }
        }
        try trial("gone") { _ in }
        try trial("gone") { try $0.write("src/d/.DS_Store") }  // Finder's own notes don't count
        try trial("changed") { try $0.write("src/d/saved just now") }
        try trial("changed") { try $0.write("src/a", "edited") }
        try trial("changed") { unlink($0.p("src/d/b")) }
        try trial("changed") { b in unlink(b.p("src/d/b")); try b.write("src/d/b", "src/d/b") }  // same text, different file
        try trial("not copied") { unlink($0.p("copy/d/e/c")) }
        try trial("not copied") { try $0.write("copy/a", "cut short") }
        try trial("changed") { chflags($0.p("src/d/e/c"), UInt32(UF_IMMUTABLE)) }
        try trial("could not remove", before: { chflags($0.p("src/d/e/c"), UInt32(UF_IMMUTABLE)) }) { _ in }
    }

    @Test func aFileSavedDuringRemovalStays() throws {
        let b = try Box()
        for i in 0..<400 { try b.write("src/d\(i % 20)/f\(i)") }
        let m = try SafeFile.Manifest(b.p("src"))
        _ = try FileCopier().copy(b.p("src"), to: b.p("copy"))
        let stop = CancellationFlag(), done = DispatchSemaphore(value: 0)
        let saved = OSAllocatedUnfairLock(initialState: [String]())
        Thread.detachNewThread {
            var n = 0
            while !stop.isCancelled {
                let p = b.p("src/d\(n % 20)/new\(n)")
                let fd = open(p, O_CREAT | O_EXCL | O_WRONLY, 0o644)
                if fd >= 0 { close(fd); saved.withLock { $0.append(p) } }
                n += 1
                usleep(200)
            }
            done.signal()
        }
        try? SafeFile.removeOriginal(m, copiedTo: b.p("copy"))
        stop.cancel()
        done.wait()
        #expect(saved.withLock { $0 }.allSatisfy { SafeFile.exists($0) }, "every file saved meanwhile is still there")
        for i in 0..<400 { #expect(b.read("copy/d\(i % 20)/f\(i)") == "src/d\(i % 20)/f\(i)") }
    }

    @Test func aLinkInAnOriginalIsNeverFollowed() throws {
        let b = try Box()
        try b.write("outside/precious"); try b.write("src/a")
        try FileManager.default.createSymbolicLink(atPath: b.p("src/link"), withDestinationPath: b.p("outside"))
        let m = try SafeFile.Manifest(b.p("src"))
        _ = try FileCopier().copy(b.p("src"), to: b.p("copy"))
        try SafeFile.removeOriginal(m, copiedTo: b.p("copy"))
        #expect(!SafeFile.exists(b.p("src")) && b.read("outside/precious") == "outside/precious")
        try SafeFile.deleteForGood(b.p("copy/link"), expected: SafeFile.identity(b.p("copy/link"))!)
        #expect(b.read("outside/precious") == "outside/precious")
    }

    @Test func deletingChecksItsTheSameItem() throws {
        let b = try Box()
        try b.write("doc", "old")
        let id = SafeFile.identity(b.p("doc"))!
        unlink(b.p("doc"))
        try b.write("doc", "a new file with the same name")
        #expect(throws: SafeFile.Refusal.changed) { try SafeFile.deleteForGood(b.p("doc"), expected: id) }
        #expect(throws: (any Error).self) { _ = try SafeFile.trash(URL(fileURLWithPath: b.p("doc")), expected: id) { unlink($0.path); return nil } }
        #expect(b.read("doc") != nil)
        try SafeFile.deleteForGood(b.p("doc"), expected: SafeFile.identity(b.p("doc"))!)
        #expect(!SafeFile.exists(b.p("doc")))
    }

    @Test func essentialFoldersAreRefused() throws {
        let h = "/Users/me"
        for p in ["/", "/Users", "/users", "/Applications", "/System", "/Volumes", "/Volumes/Backup", "/Users/someone", h, h + "/Documents",
                  h + "/documents", h + "/Library", h + "/Desktop", h + "/.Trash", h + "/Library/CloudStorage/OneDrive-Work",
                  h + "/Library/Mobile Documents/com~apple~CloudDocs", "/private/tmp"] {
            #expect(SafeFile.isEssential(p, home: h), "\(p)")
        }
        for p in [h + "/Documents/a", h + "/Desktop/x.txt", h + "/Projects", "/Applications/Old.app", "/Volumes/Backup/a", "/private/tmp/x",
                  h + "/Library/Caches"] {
            #expect(!SafeFile.isEssential(p, home: h), "\(p)")
        }
        #expect(throws: SafeFile.Refusal.essential) { try SafeFile.checkMayRemove(NSHomeDirectory()) }
        #expect(throws: SafeFile.Refusal.essential) { try SafeFile.checkMayRemove(NSHomeDirectory() + "/../" + (NSHomeDirectory() as NSString).lastPathComponent + "/Documents") }
        #expect(throws: SafeFile.Refusal.essential) { try SafeFile.checkMayRemove("/") }
        // A link to one is only a link.
        let b = try Box()
        try FileManager.default.createSymbolicLink(atPath: b.p("docs"), withDestinationPath: NSHomeDirectory() + "/Documents")
        try SafeFile.checkMayRemove(b.p("docs"))
        // The same folder reached through a link is still that folder.
        try FileManager.default.createSymbolicLink(atPath: b.p("home"), withDestinationPath: NSHomeDirectory())
        #expect(throws: SafeFile.Refusal.essential) { try SafeFile.checkMayRemove(b.p("home/Documents")) }
    }

    /// A program that can write in a folder being deleted or copied swaps
    /// its subfolders for links to somewhere precious, over and over.
    private func whileSwapping(_ b: Box, _ work: () -> Void) {
        let stop = CancellationFlag(), done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            var i = 0
            while !stop.isCancelled {
                let d = b.p("victim/d\(i % 30)")
                if rename(d, d + "-aside") == 0 {
                    symlink(b.p("precious"), d)
                    usleep(30)
                    unlink(d)
                    rename(d + "-aside", d)
                }
                i += 1
            }
            done.signal()
        }
        work()
        stop.cancel()
        done.wait()
    }

    @Test func deletingCantBeRedirected() throws {
        for _ in 0..<4 {
            let b = try Box()
            for i in 0..<30 { for j in 0..<12 { try b.write("victim/d\(i)/f\(j)") } }
            for j in 0..<12 { try b.write("precious/f\(j)") }
            whileSwapping(b) {
                for _ in 0..<20 {
                    guard let id = SafeFile.identity(b.p("victim")) else { break }
                    try? SafeFile.deleteForGood(b.p("victim"), expected: id)
                }
            }
            for j in 0..<12 { #expect(b.read("precious/f\(j)") == "precious/f\(j)") }
        }
    }

    @Test func aCopyDoesntFollowALinkPutThereMeanwhile() throws {
        let b = try Box()
        for i in 0..<30 { try b.write("victim/d\(i)/f", "ok") }
        try b.write("precious/f", "secret")
        let c = FileCopier()
        var swapped = false
        // Swapped for good just before copying reaches it.
        rename(b.p("victim/d7"), b.p("kept"))
        symlink(b.p("precious"), b.p("victim/d7"))
        swapped = true
        #expect(swapped)
        _ = try c.copy(b.p("victim"), to: b.p("copy"))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: b.p("copy/d7"))) == b.p("precious"), "copied as a link")
        whileSwapping(b) { for n in 0..<15 { _ = try? FileCopier().copy(b.p("victim"), to: b.p("copy\(n)")) } }
        for n in 0..<15 {
            for i in 0..<30 where SafeFile.isFolder(b.p("copy\(n)/d\(i)")) { #expect(b.read("copy\(n)/d\(i)/f") != "secret") }
        }
    }

    @Test func aDeletedResultLeadsNowhere() throws {
        let t = try TempTree()
        let idx = t.build()
        let r = SearchEngine.search("report-draft", options: SearchOptions(), in: idx)!
        #expect(r.count == 1)
        let id = idx.lookup(path: t.root.appendingPathComponent("Documents/report-draft.docx").path)!
        idx.lock.write { idx.markDeletedSubtree(Int(id)) }
        // It used to come out as ".../Documents/", the folder it was in.
        #expect(r.info(at: 0).path == FileIndex.gonePath && !SafeFile.exists(r.info(at: 0).path))
        let folder = t.root.appendingPathComponent("Documents").path
        #expect(SafeFile.identity(folder + "/\0\0") == nil)
        #expect(throws: (any Error).self) { try SafeFile.checkMayRemove(folder + "/\0") }
        #expect(throws: (any Error).self) { try SafeFile.move(folder + "/\0", to: t.root.path + "/moved") }
        #expect(SafeFile.isFolder(folder))
    }

    @Test func hugePatternsAreRefused() {
        for p in ["((((a{100}){100}){100}){100})", "((((){255}){255}){255})", "(((a{0,1}){12}){12}){13}", "(a{1,255}){1,255}", "a{255}{255}", "((x{50}){50}){50}"] {
            #expect(RegexCheck.problem(p) != nil, "\(p)")
        }
        for p in [#"^IMG_\d{4}"#, "[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}", "a{255}", "[{(]x{2}", #"\{9999\}"#, "(ab|cd){1,40}"] {
            #expect(RegexCheck.problem(p) == nil, "\(p)")
        }
    }

    @Test func quotedValuesReadBackExactly() {
        for v in [#"a"#, #"Say "hi""#, #"ends in \"#, #"two \\"#, #"\"x\""#, #"a\b"#, #"\\" y"#, "Q1, 2024 *"] {
            #expect(SearchQuery.parse("tag:" + SearchQuery.quoted(v) + " report").tagPatterns == [FinderTags.literal(FinderTags.fold(v))], "\(v)")
            #expect(SearchQuery.parse("in:" + SearchQuery.quoted("/x/" + v) + " report").scopePath == "/x/" + v, "\(v)")
        }
        #expect(SearchQuery.parse(#"tag:"foo\" report"#).highlightTerms == ["report"])
    }

    /// Runs `work`, swapping `folder` for a link to `target` at the very
    /// moment it's about to be opened.
    private func trap(_ folder: String, _ target: String, _ work: () throws -> Void) rethrows {
        var sprung = 0
        let me = pthread_self()
        SafeFile.aboutToOpen = { name in
            guard pthread_equal(me, pthread_self()) != 0, name == (folder as NSString).lastPathComponent else { return }
            if rename(folder, folder + "-aside") == 0 { symlink(target, folder); sprung += 1 }
        }
        defer { SafeFile.aboutToOpen = nil }
        try work()
        #expect(sprung == 1, "the trap was sprung")
    }

    @Test func aSwapAtTheWorstMomentReachesNothing() throws {
        let b = try Box()
        try b.write("victim/trapped/f", "ok"); try b.write("precious/f", "secret")
        trap(b.p("victim/trapped"), b.p("precious")) {
            try? SafeFile.deleteForGood(b.p("victim"), expected: SafeFile.identity(b.p("victim"))!)
        }
        #expect(b.read("precious/f") == "secret")
        let c = try Box()
        try c.write("victim/trapped/f", "ok"); try c.write("victim/other", "ok"); try c.write("precious/f", "secret")
        let copier = FileCopier()
        trap(c.p("victim/trapped"), c.p("precious")) { #expect((try? copier.copy(c.p("victim"), to: c.p("copy"))) == .partial) }
        #expect(c.read("copy/other") == "ok" && !SafeFile.exists(c.p("copy/trapped/f")) && copier.skipped.count == 1)
    }

    @Test func aTrashThatsALinkIsntEmptied() throws {
        let b = try Box()
        try b.write("precious/f"); try b.write("trash/501/f"); try b.write("trash/501/d/g")
        symlink(b.p("precious"), b.p("trash/502"))
        symlink(b.p("trash"), b.p("linked"))
        for t in ["trash/502", "linked/501"] {
            // By a link on the way, only its real place is used; a link itself, never.
            _ = try? SafeFile.emptyTrash(b.p(t), drive: b.path)
        }
        #expect(b.read("precious/f") != nil)
        try b.write("trash/501/f")
        #expect(try SafeFile.emptyTrash(b.p("trash/501"), drive: b.path) == 0)
        #expect(SafeFile.isFolder(b.p("trash/501")) && !SafeFile.exists(b.p("trash/501/f")) && !SafeFile.exists(b.p("trash/501/d")))
        #expect(throws: (any Error).self) { try SafeFile.emptyTrash("/private/var/root", drive: "/") }
    }

    /// Documents, Desktop and Pictures have this rule.
    @Test func aFolderNobodyMayDeleteCopies() throws {
        let b = try Box()
        try b.write("docs/a"); try b.write("docs/in/b")
        func rule(_ p: String, _ on: String) throws {
            let t = Process()
            t.executableURL = URL(fileURLWithPath: "/bin/chmod")
            t.arguments = on == "+" ? ["+a", "everyone deny delete", p] : ["-N", p]
            try t.run(); t.waitUntilExit()
        }
        for p in ["docs", "docs/in", "docs/a"] { try rule(b.p(p), "+") }
        #expect(try FileCopier().copy(b.p("docs"), to: b.p("copy")) == .complete)
        #expect(b.read("copy/in/b") == "docs/in/b" && !b.all.contains { $0.hasPrefix(".mfe-work") })
        let rules = acl_get_link_np(b.p("copy"), ACL_TYPE_EXTENDED)
        #expect(rules != nil, "the copy has the rule too")
        // And one that's thrown away half-way leaves nothing.
        #expect(throws: (any Error).self) { try FileCopier().copy(b.p("docs"), into: b.path) { _, _ in throw CancellationError() } }
        #expect(!b.all.contains { $0.hasPrefix(".mfe-work") })
        for p in ["docs", "docs/in", "docs/a", "copy", "copy/in", "copy/a"] { try rule(b.p(p), "-") }
    }

    @Test func hardLinksAndReadOnlyFoldersInAMove() throws {
        let b = try Box()
        try b.write("src/one"); try b.write("src/d/x")
        link(b.p("src/one"), b.p("src/d/two"))
        var m = try SafeFile.Manifest(b.p("src"))
        _ = try FileCopier().copy(b.p("src"), to: b.p("copy"))
        try SafeFile.removeOriginal(m, copiedTo: b.p("copy"))
        #expect(!SafeFile.exists(b.p("src")) && b.read("copy/d/two") == "src/one")
        // One that can't be removed keeps all of the original, not half.
        try b.write("ro/a"); try b.write("ro/d/b")
        chmod(b.p("ro/d"), 0o555)
        m = try SafeFile.Manifest(b.p("ro"))
        _ = try FileCopier().copy(b.p("ro"), to: b.p("ro copy"))
        #expect(throws: SafeFile.KeptOriginal.self) { try SafeFile.removeOriginal(m, copiedTo: b.p("ro copy")) }
        #expect(b.read("ro/a") != nil && b.read("ro/d/b") != nil)
    }

    @Test func copiesKeepWhatTheyShould() throws {
        let b = try Box()
        try b.write("src/f"); try b.write("src/tool"); try b.write("src/d/g")
        chmod(b.p("src/tool"), 0o4755)
        setxattr(b.p("src/f"), "com.example.x", "v", 1, 0, 0)
        symlink("f", b.p("src/link"))
        mkfifo(b.p("src/pipe"), 0o600)
        var old = [timeval(tv_sec: 1_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000, tv_usec: 0)]
        utimes(b.p("src/f"), &old); utimes(b.p("src/d"), &old)
        let c = FileCopier()
        #expect(try c.copy(b.p("src"), to: b.p("copy")) == .partial)
        #expect(c.skipped.map { ($0.path as NSString).lastPathComponent } == ["pipe"], "a pipe can't be copied, and doesn't hang")
        var st = stat()
        for f in ["f", "d"] { lstat(b.p("copy/" + f), &st); #expect(st.st_mtimespec.tv_sec == 1_000_000, "\(f)") }
        lstat(b.p("copy/tool"), &st)
        #expect(st.st_mode & 0o7777 == 0o755)
        #expect(getxattr(b.p("copy/f"), "com.example.x", nil, 0, 0, 0) == 1)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: b.p("copy/link")) == "f")
    }

    /// Moves between real drives: MFE_TEST_DRIVES lists folders on them.
    /// scripts/test-drives.sh makes disk images for it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MFE_TEST_DRIVES"] != nil)) func betweenDrives() throws {
        let drives = ProcessInfo.processInfo.environment["MFE_TEST_DRIVES"]!.split(separator: ":").map(String.init)
        for from in drives {
            for to in drives where to != from {
                let src = from + "/thing", dst = to + "/thing"
                for n in ["a.txt", "caf\u{e9}.txt", "sub/한국어 📁/x", "sub/empty", ".DS_Store"] {
                    let u = URL(fileURLWithPath: src + "/" + n)
                    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data((n.hasSuffix("empty") ? "" : n).utf8).write(to: u)
                    setxattr(u.path, "com.example.x", "value", 5, 0, 0)
                }
                let m = try SafeFile.Manifest(src)
                let c = FileCopier()
                #expect(try c.copy(src, to: dst) == .complete, "\(from) to \(to): \(c.skipped)")
                #expect(throws: Never.self, "\(from) to \(to)") { try SafeFile.removeOriginal(m, copiedTo: dst) }
                #expect(!SafeFile.exists(src), "\(from) to \(to)")
                #expect(try String(contentsOfFile: dst + "/caf\u{e9}.txt", encoding: .utf8) == "caf\u{e9}.txt")
                #expect(getxattr(dst + "/a.txt", "com.example.x", nil, 0, 0, 0) == 5)
                try SafeFile.move(dst + "/caf\u{e9}.txt", to: dst + "/CAFE")
                #expect(throws: (any Error).self) { try SafeFile.move(dst + "/a.txt", to: dst + "/CAFE") }
                try SafeFile.deleteForGood(dst, expected: SafeFile.identity(dst)!)
                #expect(!SafeFile.exists(dst))
                #expect(try FileManager.default.contentsOfDirectory(atPath: to).filter { $0.hasPrefix(".mfe") }.isEmpty)
            }
        }
    }

    @Test func workLeftByACrashIsRemovedAndNothingElse() throws {
        let b = try Box()
        let notes = URL(fileURLWithPath: b.p("Work"))
        SafeFile.Stage.notes = notes
        defer { SafeFile.Stage.notes = nil }
        func note(_ id: String, _ path: String) throws { try b.write("Work/" + id, path) }
        // One in use is left alone, and leaves no note when it's done.
        let live = try SafeFile.Stage(in: b.path)
        #expect(SafeFile.Stage.removeLeftovers() == 0 && SafeFile.isFolder(live.path))
        live.remove()
        #expect(try FileManager.default.contentsOfDirectory(atPath: notes.path).isEmpty)
        // One left by a crash goes.
        let id = UUID().uuidString
        try b.write(".mfe-work-\(id)/half"); try note(id, b.p(".mfe-work-\(id)"))
        #expect(SafeFile.Stage.removeLeftovers() == 1 && !SafeFile.exists(b.p(".mfe-work-\(id)")))
        // Notes that ask for anything else get nothing.
        try b.write("precious/f")
        let x = UUID().uuidString, y = UUID().uuidString, z = UUID().uuidString, w = UUID().uuidString
        try note(x, b.p("precious"))
        symlink(b.p("precious"), b.p(".mfe-work-\(y)")); try note(y, b.p(".mfe-work-\(y)"))
        try b.write(".mfe-work-\(z)/theirs"); try note(w, b.p(".mfe-work-\(z)"))
        try note("not an id", b.p("precious"))
        #expect(SafeFile.Stage.removeLeftovers() == 0)
        #expect(b.read("precious/f") != nil && b.read(".mfe-work-\(z)/theirs") != nil && SafeFile.exists(b.p(".mfe-work-\(y)")))
        // A drive that isn't connected: remembered for later.
        let away = UUID().uuidString
        try note(away, b.p("away/.mfe-work-\(away)"))
        #expect(SafeFile.Stage.removeLeftovers() == 0 && b.read("Work/" + away) != nil)
        // A locked pipe in one doesn't make it wait for ever.
        let id2 = UUID().uuidString
        try b.write(".mfe-work-\(id2)/f"); try note(id2, b.p(".mfe-work-\(id2)"))
        mkfifo(b.p(".mfe-work-\(id2)/pipe"), 0o600)
        lchflags(b.p(".mfe-work-\(id2)/pipe"), UInt32(UF_IMMUTABLE))
        #expect(SafeFile.Stage.removeLeftovers() == 1 && !SafeFile.exists(b.p(".mfe-work-\(id2)")))
    }

    /// A program swaps the app's support folder for a link to somewhere it
    /// can't reach itself.
    @Test func cleaningUpCantBeSentElsewhere() throws {
        let b = try Box()
        let id = UUID().uuidString
        try b.write("private/Work/" + id, "not a note"); try b.write("private/Renames/keep.journal/f"); try b.write("private/Renames/x.journal")
        symlink(b.p("private"), b.p("support"))
        SafeFile.Stage.notes = URL(fileURLWithPath: b.p("support/Work"))
        defer { SafeFile.Stage.notes = nil }
        // Not even an empty folder is made through it.
        symlink(b.p("bare"), b.p("support 2")); mkdir(b.p("bare"), 0o755)
        SafeFile.Stage.notes = URL(fileURLWithPath: b.p("support 2/Work"))
        try SafeFile.Stage(in: b.path).remove()
        #expect(BatchRename.newJournal(key: SymmetricKey(size: .bits256), folder: URL(fileURLWithPath: b.p("support 2/Renames"))) == nil)
        #expect(!b.all.contains { $0.hasPrefix("bare/") })
        SafeFile.Stage.notes = URL(fileURLWithPath: b.p("support/Work"))
        let before = b.all, key = SymmetricKey(size: .bits256)
        #expect(SafeFile.Stage.removeLeftovers() == 0)
        #expect(BatchRename.interrupted(key: key, folder: URL(fileURLWithPath: b.p("support/Renames"))).isEmpty)
        #expect(BatchRename.newJournal(key: key, folder: URL(fileURLWithPath: b.p("support/Renames"))) == nil)
        try SafeFile.Stage(in: b.path).remove()
        #expect(b.all == before)
        // Nor, without the link, is anything removed that isn't the app's.
        SafeFile.Stage.notes = URL(fileURLWithPath: b.p("private/Work"))
        #expect(SafeFile.Stage.removeLeftovers() == 0)
        #expect(BatchRename.interrupted(key: key, folder: URL(fileURLWithPath: b.p("private/Renames"))).isEmpty)
        #expect(b.all == before)
    }

    /// The private folder is swapped for a link just before the finished
    /// copy is moved out of it.
    @Test func aSwappedStageMovesNothingElse() throws {
        let b = try Box()
        try b.write("Report", "public"); try b.write("precious/Report", "secret")
        _ = try? FileCopier().copy(b.p("Report"), into: b.path) { staged, _ in
            let stage = (staged.path as NSString).deletingLastPathComponent
            #expect(rename(stage, b.p("aside")) == 0)
            symlink(b.p("precious"), stage)
            _ = try SafeFile.placeCopy(staged) { _ in b.p("copy") }
        }
        #expect(b.read("precious/Report") == "secret" && b.read("copy") == "public")
        // A move on one drive: the folder it's in is swapped.
        try b.write("shared/Report", "public")
        let id = SafeFile.identity(b.p("shared/Report"))
        let held = try SafeFile.Held(b.p("shared/Report"), expected: id)
        rename(b.p("shared"), b.p("shared aside")); symlink(b.p("precious"), b.p("shared"))
        #expect(throws: SafeFile.Refusal.changed) { try SafeFile.Held(b.p("shared/Report"), expected: id) }
        _ = try SafeFile.place(held) { _ in b.p("moved") }
        #expect(b.read("precious/Report") == "secret" && b.read("moved") == "public")
    }

    /// On a background thread, whose stack is small.
    @Test func veryDeepFoldersDontCrash() throws {
        let b = try Box()
        SafeFile.Stage.notes = URL(fileURLWithPath: b.p("Work"))
        defer { SafeFile.Stage.notes = nil }
        func deep(_ name: String, _ levels: Int) {
            _ = SafeFile.moreOpenFiles
            mkdir(b.p(name), 0o755)
            var fd = open(b.p(name), SafeFile.search)
            for _ in 0..<levels {
                mkdirat(fd, "d", 0o755)
                let next = openat(fd, "d", SafeFile.search)
                close(fd)
                fd = next
            }
            close(fd)
        }
        let id = UUID().uuidString
        SafeFile.deepest = 450
        defer { SafeFile.deepest = 2000 }
        deep("src", 400); deep(".mfe-work-" + id, 400); deep("too deep", 500)
        try b.write("Work/" + id, b.p(".mfe-work-" + id))
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var outcome: FileCopier.Outcome?, removed = 0, deeper: FileCopier.Outcome?
        Thread.detachNewThread {
            outcome = try? FileCopier().copy(b.p("src"), to: b.p("copy"))
            deeper = try? FileCopier().copy(b.p("too deep"), to: b.p("copy 2"))
            removed = SafeFile.Stage.removeLeftovers()
            for n in ["src", "copy", "copy 2"] { try? SafeFile.deleteForGood(b.p(n), expected: SafeFile.identity(b.p(n))!) }
            done.signal()
        }
        done.wait()
        #expect(outcome == .complete && deeper == .partial && removed == 1)
        #expect(!SafeFile.exists(b.p("src")) && !SafeFile.exists(b.p("copy")) && !SafeFile.exists(b.p("copy 2")))
        // Deeper than it goes: refused, then taken apart here.
        #expect(throws: (any Error).self) { try SafeFile.deleteForGood(b.p("too deep"), expected: SafeFile.identity(b.p("too deep"))!) }
        var fd = open(b.p("too deep"), SafeFile.search)
        for _ in 0..<250 { let next = openat(fd, "d", SafeFile.search); close(fd); fd = next }
        #expect(renameat(fd, "d", AT_FDCWD, b.p("rest")) == 0)
        close(fd)
        for n in ["too deep", "rest"] { try SafeFile.deleteForGood(b.p(n), expected: SafeFile.identity(b.p(n))!) }
    }

    /// A folder with a rule against deleting what's in it.
    @Test func aThrownAwayCopyWithRulesLeavesNothing() throws {
        let b = try Box()
        try b.write("src/in/f")
        let acl = try #require(acl_from_text("!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:delete_child\n"))
        for p in ["src", "src/in"] { #expect(acl_set_link_np(b.p(p), ACL_TYPE_EXTENDED, acl) == 0) }
        #expect(throws: CancellationError.self) { try FileCopier().copy(b.p("src"), into: b.path) { _, _ in throw CancellationError() } }
        #expect(b.all == ["src", "src/in", "src/in/f"])
        for p in ["src", "src/in"] { acl_set_link_np(b.p(p), ACL_TYPE_EXTENDED, acl_init(1)!) }
    }

    @Test func puttingBackANameInOtherCapitals() throws {
        let b = try Box()
        try b.write("a")
        try SafeFile.move(b.p("a"), to: b.p("A"))
        try SafeFile.move(SafeFile.Held(b.p("A"), expected: SafeFile.identity(b.p("A"))), to: b.p("a"))
        #expect(b.all == ["a"])
        try b.write("b")
        #expect(throws: POSIXError.self) { try SafeFile.move(SafeFile.Held(b.p("a"), expected: SafeFile.identity(b.p("a"))), to: b.p("b")) }
        #expect(b.read("a") == "a" && b.read("b") == "b")
    }

    // MARK: Archives

    private func free(_ b: Box, _ name: String) -> (Int) -> String { { b.p($0 == 0 ? name : name + " \($0 + 1)") } }

    @Test func archivesHoldWhatWasChosen() throws {
        let b = try Box(), go = CancellationFlag()
        try b.write("one/-a"); try b.write("one/é/b"); try b.write("two/-a", "second"); try b.write("top"); try b.write("top 2")
        setxattr(b.p("one/-a"), "com.example.x", "v", 1, 0, 0)
        symlink("-a", b.p("one/link"))
        func items(_ n: [String]) -> [Archive.Item] { n.map { Archive.Item(b.p($0)) } }
        func unpack(_ zip: String?) throws -> [String] {
            let archive = try #require(zip)
            let out = try #require(try Archive.extract(Archive.Item(archive), into: b.path, cancel: go, name: free(b, "out")))
            defer { try? FileManager.default.removeItem(atPath: out) }
            return (FileManager.default.enumerator(atPath: out)?.allObjects as? [String] ?? []).sorted()
        }
        try b.write("x.zip", "mine")
        let folder = try Archive.compress(items(["one"]), into: b.path, cancel: go, name: free(b, "x.zip"))
        #expect(folder == b.p("x.zip 2") && b.read("x.zip") == "mine")
        rename(b.p("x.zip 2"), b.p("f.zip"))
        #expect(try unpack(b.p("f.zip")).map(\.precomposedStringWithCanonicalMapping) == ["one", "one/-a", "one/link", "one/é", "one/é/b"])
        let out = try #require(try Archive.extract(Archive.Item(b.p("f.zip")), into: b.path, cancel: go, name: free(b, "kept")))
        #expect(getxattr(out + "/one/-a", "com.example.x", nil, 0, 0, 0) == 1 && b.read("kept/one/link") == "one/-a")
        #expect(try unpack(Archive.compress(items(["top"]), into: b.path, cancel: go, name: free(b, "s.zip"))) == ["top"])
        #expect(try unpack(Archive.compress(items(["one/-a", "one/link"]), into: b.path, cancel: go, name: free(b, "m.zip"))) == ["-a", "link"])
        #expect(try unpack(Archive.compress(items(["one/-a", "two/-a", "top"]), into: b.path, cancel: go, name: free(b, "d.zip"))) == ["-a", "-a (2)", "top"])
        // tar, a broken archive, and Stop.
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        t.arguments = ["-czf", b.p("t.tgz"), "-C", b.path, "one"]
        try t.run(); t.waitUntilExit()
        #expect(try unpack(b.p("t.tgz")).count == 5)
        try b.write("bad.zip", "not an archive"); try b.write("bad.tar", "nor this")
        for n in ["bad.zip", "bad.tar"] {
            #expect(throws: Archive.Failure.self) { try Archive.extract(Archive.Item(b.p(n)), into: b.path, cancel: go, name: free(b, "bad")) }
        }
        let stop = CancellationFlag()
        stop.cancel()
        #expect(try Archive.compress(items(["one", "top"]), into: b.path, cancel: stop, name: free(b, "no.zip")) == nil)
        #expect(!b.all.contains { $0.hasPrefix(".mfe") || $0.hasPrefix("no") || $0 == "bad" })
    }

    /// The folders a tool works in are swapped for links just before it runs.
    @Test func archivesCantBeSentElsewhere() throws {
        let go = CancellationFlag(), me = pthread_self()
        func when(_ name: String, _ swap: @escaping () -> Void, _ work: () -> Void) {
            var done = false
            SafeFile.aboutToOpen = { n in
                guard pthread_equal(me, pthread_self()) != 0, n == name, !done else { return }
                done = true
                swap()
            }
            work()
            SafeFile.aboutToOpen = nil
            #expect(done)
        }
        func swapStage(_ b: Box) {
            let stage = b.p(try! FileManager.default.contentsOfDirectory(atPath: b.path).first { $0.hasPrefix(".mfe-work") }!)
            rename(stage, b.p("aside"))
            mkdir(stage, 0o755)
            symlink(b.p("precious"), stage + "/contents")
        }
        func check(_ b: Box) {
            #expect(b.read("precious/notes") == "secret" && b.all.filter { $0.hasPrefix("precious/") } == ["precious/notes"])
            for f in b.all where !f.hasPrefix("precious") && !SafeFile.isFolder(b.p(f)) {
                #expect(b.read(f)?.contains("secret") != true)
                if f.hasSuffix(".zip"), f != "a.zip" {
                    let t = Process(), out = Pipe()
                    t.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); t.arguments = ["-p", b.p(f)]; t.standardOutput = out; t.standardError = FileHandle.nullDevice
                    try? t.run()
                    #expect(!String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("secret"), "\(f)")
                }
            }
        }
        func box() throws -> Box {
            let b = try Box()
            try b.write("precious/notes", "secret"); try b.write("one/notes", "public"); try b.write("two/other", "public")
            return b
        }
        // Several folders: the stage goes while the second is copied.
        var b = try box()
        when("other", { swapStage(b) }) { _ = try? Archive.compress([.init(b.p("one/notes")), .init(b.p("two/other"))], into: b.path, cancel: go, name: free(b, "z.zip")) }
        check(b)
        // One folder, swapped itself.
        b = try box()
        when("/usr/bin/ditto", { rename(b.p("one"), b.p("aside")); symlink(b.p("precious"), b.p("one")) }) {
            _ = try? Archive.compress([.init(b.p("one"))], into: b.path, cancel: go, name: free(b, "z.zip"))
        }
        check(b)
        // Several in one folder.
        b = try box()
        try b.write("one/more", "public")
        when("/usr/bin/zip", { rename(b.p("one"), b.p("aside")); symlink(b.p("precious"), b.p("one")) }) {
            _ = try? Archive.compress([.init(b.p("one/notes")), .init(b.p("one/more"))], into: b.path, cancel: go, name: free(b, "z.zip"))
        }
        check(b)
        // Extracting, where the names are the same.
        b = try box()
        _ = try Archive.compress([.init(b.p("one/notes"))], into: b.path, cancel: go, name: free(b, "a.zip"))
        when("/usr/bin/ditto", { swapStage(b) }) { _ = try? Archive.extract(.init(b.p("a.zip")), into: b.path, cancel: go, name: free(b, "out")) }
        check(b)
        // Chosen, then something else has its place.
        b = try box()
        let chosen = Archive.Item(b.p("one/notes"))
        rename(b.p("one"), b.p("aside")); symlink(b.p("precious"), b.p("one"))
        #expect(throws: SafeFile.Refusal.changed) { try Archive.compress([chosen], into: b.path, cancel: go, name: free(b, "z.zip")) }
        #expect(throws: SafeFile.Refusal.changed) { try FileCopier().copy(chosen.path, expected: chosen.id, into: b.path) { _, _ in } }
        check(b)
    }

    /// One folder inside that nobody may delete keeps all of the original.
    @Test func aFolderNobodyMayDeleteKeepsTheWholeOriginal() throws {
        for inner in ["src/Documents", "src", "src/a"] {
            let b = try Box()
            for n in ["src/a", "src/Documents/b", "src/z"] { try b.write(n) }
            let rule = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:delete\n"
            let acl = try #require(acl_from_text(rule)), none = acl_init(1)!
            #expect(acl_set_link_np(b.p(inner), ACL_TYPE_EXTENDED, acl) == 0)
            let m = try SafeFile.Manifest(b.p("src"))
            #expect(try FileCopier().copy(b.p("src"), to: b.p("copy")) == .complete)
            #expect(throws: SafeFile.KeptOriginal.self) { try SafeFile.removeOriginal(m, copiedTo: b.p("copy")) }
            for n in ["src/a", "src/Documents/b", "src/z"] { #expect(b.read(n) == n) }
            #expect(m.isAllThere)
            for p in [inner, "copy" + inner.dropFirst(3)] { acl_set_link_np(b.p(p), ACL_TYPE_EXTENDED, none) }
        }
    }

    /// "._name" beside "name", on every pair of drives, is either in the
    /// copy or keeps the original.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MFE_TEST_DRIVES"] != nil)) func dotUnderscoreFilesArentLost() throws {
        let drives = ProcessInfo.processInfo.environment["MFE_TEST_DRIVES"]!.split(separator: ":").map(String.init)
        for from in drives {
            for to in drives where to != from {
                let src = from + "/pair", dst = to + "/pair"
                mkdir(src, 0o755); mkdir(src + "/sub", 0o755)
                for n in ["notes.txt", "._notes.txt", "._sub", "._alone"] { try Data(("real " + n).utf8).write(to: URL(fileURLWithPath: src + "/" + n), options: []) }
                func text(_ n: String) -> String? { FileManager.default.contents(atPath: n).map { String(decoding: $0, as: UTF8.self) } }
                let real = ["notes.txt", "._notes.txt", "._sub", "._alone"].filter { text(src + "/" + $0) == "real " + $0 }
                #expect(real.count >= 3, "\(from): \(real)")
                let m = try SafeFile.Manifest(src), c = FileCopier()
                let outcome = try c.copy(src, to: dst)
                if outcome == .complete { try? SafeFile.removeOriginal(m, copiedTo: dst) } else { #expect(m.isAllThere) }
                for n in real { #expect(text(src + "/" + n) == "real " + n || text(dst + "/" + n) == "real " + n, "\(from) to \(to): \(n) is lost") }
                if outcome == .complete { #expect(!SafeFile.exists(src)) }
                for p in [src, dst] where SafeFile.exists(p) { try SafeFile.deleteForGood(p, expected: SafeFile.identity(p)!) }
            }
        }
    }

    /// The same two chosen by themselves, or the "._" one there already.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MFE_TEST_DRIVES"] != nil)) func nothingTakesTheNameOfADotUnderscoreFile() throws {
        let b = try Box()
        for drive in ProcessInfo.processInfo.environment["MFE_TEST_DRIVES"]!.split(separator: ":").map(String.init) {
            let real = drive + "/._notes.txt"
            func text(_ n: String) -> String? { FileManager.default.contents(atPath: n).map { String(decoding: $0, as: UTF8.self) } }
            try Data("real".utf8).write(to: URL(fileURLWithPath: real), options: [])
            try b.write("notes.txt"); setxattr(b.p("notes.txt"), "com.example.x", "v", 1, 0, 0)
            let separate = SafeFile.isTaken(drive + "/notes.txt")
            #expect(separate == (drive.contains("ExFAT") || drive.contains("DOS")), "\(drive)")
            var at = ""
            _ = try FileCopier().copy(b.p("notes.txt"), into: drive) { s, _ in
                at = try SafeFile.placeCopy(s) { drive + ($0 == 0 ? "/notes.txt" : "/notes (\($0 + 1)).txt") }
            }
            #expect(at.hasSuffix(separate ? "/notes (2).txt" : "/notes.txt") && text(at) == "notes.txt" && text(real) == "real", "\(drive)")
            if separate {
                #expect(throws: POSIXError.self) { try SafeFile.move(at, to: drive + "/notes.txt") }
                #expect(throws: POSIXError.self) { try SafeFile.createEmptyFile(drive + "/notes.txt") }
            }
            #expect(text(real) == "real" && text(at) == "notes.txt", "\(drive)")
            // The other way round, and with macOS's own "._" file there.
            unlink(real)
            try SafeFile.move(at, to: drive + "/other"); try SafeFile.move(drive + "/other", to: drive + "/notes.txt")
            #expect(getxattr(drive + "/notes.txt", "com.example.x", nil, 0, 0, 0) == 1, "\(drive)")
            try SafeFile.move(drive + "/notes.txt", to: drive + "/Notes.txt")
            unlink(drive + "/Notes.txt")
        }
    }

    /// Room for the files but not for a folder's own details.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MFE_TEST_DRIVES"] != nil)) func aFullDriveKeepsTheOriginal() throws {
        let drives = ProcessInfo.processInfo.environment["MFE_TEST_DRIVES"]!.split(separator: ":").map(String.init)
        let b = try Box()
        try b.write("src/sub/f")
        let big = [UInt8](repeating: 7, count: 100_000)
        #expect(setxattr(b.p("src/sub"), "com.example.big", big, big.count, 0, 0) == 0)
        func fill(_ drive: String, leaving: Int) {
            var fs = statfs()
            statfs(drive, &fs)
            let room = Int(fs.f_bavail) * Int(fs.f_bsize) - leaving
            let fd = open(drive + "/filler", O_CREAT | O_WRONLY | O_APPEND, 0o600)
            var chunk = [UInt8](repeating: 1, count: 1 << 20), left = room
            while left > 0 { let n = write(fd, &chunk, min(left, chunk.count)); if n <= 0 { break }; left -= n }
            fsync(fd); close(fd)
        }
        for drive in drives {
            for leaving in [40_000, 60_000, 90_000, 400_000] {
                fill(drive, leaving: leaving)
                let m = try SafeFile.Manifest(b.p("src")), dst = drive + "/copy"
                let outcome = try? FileCopier().copy(b.p("src"), to: dst)
                if outcome == .complete { #expect(getxattr(dst + "/sub", "com.example.big", nil, 0, 0, 0) == big.count, "\(drive), \(leaving) left") }
                #expect(m.isAllThere)
                if SafeFile.exists(dst) { try SafeFile.deleteForGood(dst, expected: SafeFile.identity(dst)!) }
                #expect(try FileManager.default.contentsOfDirectory(atPath: drive).filter { $0.hasPrefix(".mfe") }.isEmpty)
                unlink(drive + "/filler")
            }
            // A rename that can't be written down doesn't happen, and those
            // before it can still be put back.
            let folder = URL(fileURLWithPath: drive + "/Renames"), key = SymmetricKey(size: .bits256)
            try b.write("n0")
            var j: BatchRename.Journal? = try #require(BatchRename.newJournal(key: key, folder: folder))
            fill(drive, leaving: 0)
            var n = 0
            while n < 20_000, (try? SafeFile.move(b.p("n\(n)"), to: b.p("n\(n + 1)"), j)) != nil { n += 1 }
            #expect(n < 20_000 && SafeFile.exists(b.p("n\(n)")), "\(drive)")
            j = nil
            unlink(drive + "/filler")
            if n > 0 {
                let cut = BatchRename.interrupted(key: key, folder: folder)
                #expect(cut.count == 1, "\(drive), after \(n)")
                if let c = cut.first { #expect(BatchRename.putBack(c).restored == n && b.read("n0") == "n0", "\(drive)") }
            }
            for f in b.all where f.hasPrefix("n") { unlink(b.p(f)) }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// A drive pulled out part-way: MFE_TEST_PULL is a folder on this Mac's
    /// drive, then a disk image's folder. scripts/test-drives.sh sets it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MFE_TEST_PULL"] != nil)) func aDrivePulledOutMidMove() throws {
        let parts = ProcessInfo.processInfo.environment["MFE_TEST_PULL"]!.split(separator: ":").map(String.init)
        let here = parts[0], image = parts[1], drive = parts[2], removing = parts[3] == "source"
        let src = (removing ? drive : here) + "/thing", dst = (removing ? here : drive) + "/thing"
        for i in 0..<60 {
            let u = URL(fileURLWithPath: src + "/d\(i % 6)/f\(i)")
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: UInt8(i), count: 40_000).write(to: u)
        }
        let m = try SafeFile.Manifest(src)
        func pull() {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["detach", "-quiet", "-force", drive]
            try? p.run(); p.waitUntilExit()
        }
        let me = pthread_self()
        var opened = 0
        SafeFile.aboutToOpen = { _ in
            guard pthread_equal(me, pthread_self()) != 0 else { return }
            opened += 1
            if opened == 30 { pull() }
        }
        defer { SafeFile.aboutToOpen = nil }
        let outcome = try? FileCopier().copy(src, to: dst)
        if outcome == .complete { try? SafeFile.removeOriginal(m, copiedTo: dst) }
        #expect(outcome != .complete, "a copy cut short never counts as complete")
        SafeFile.aboutToOpen = nil
        if removing {
            #expect(throws: Never.self) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                p.arguments = ["attach", "-quiet", "-nobrowse", "-mountpoint", drive, image]
                try p.run(); p.waitUntilExit()
            }
        }
        for i in 0..<60 {
            #expect(FileManager.default.contents(atPath: src + "/d\(i % 6)/f\(i)") == Data(repeating: UInt8(i), count: 40_000), "original \(i)")
        }
    }
}
