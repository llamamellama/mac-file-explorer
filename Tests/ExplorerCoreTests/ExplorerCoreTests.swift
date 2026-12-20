import CryptoKit
import Foundation
import Testing
@testable import ExplorerCore

/// Builds a small folder tree in a temporary directory.
final class TempTree {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mfe-tests-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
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
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mfe-rank-\(UUID().uuidString)").resolvingSymlinksInPath()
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
        #expect(names(SearchEngine.search("quarterly", options: SearchOptions(), in: idx)).isEmpty)
        #expect(names(SearchEngine.search("beach", options: SearchOptions(), in: idx)) == ["beach.png"])

        // A recursive refresh from above doesn't reach a skipped folder.
        idx.refresh(directories: [(path: t.path, recursive: true)], configuration: config,
                    skipping: [t.path + "/Documents"])
        #expect(idx.isUnlisted(path: t.path + "/Documents"))

        idx.refresh(directories: [(path: t.path + "/Documents", recursive: true)], configuration: config)
        #expect(!idx.isUnlisted(path: t.path + "/Documents"))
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
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mfe-index-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: file) }
        let key = SymmetricKey(size: .bits256)
        try IndexStore.save(idx, to: file, key: key)
        // The file must not contain names in the clear.
        let raw = try Data(contentsOf: file)
        #expect(raw.range(of: Data("beach.png".utf8)) == nil)
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        // A different key, or no key, can't read it.
        #expect(throws: (any Error).self) { try IndexStore.load(from: file, key: SymmetricKey(size: .bits256)) }
        #expect(throws: (any Error).self) { try IndexStore.load(from: file, key: nil) }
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
}

@Suite struct QueryParserTests {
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
}
