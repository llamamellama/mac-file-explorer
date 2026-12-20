import CryptoKit
import Foundation

/// Owns the live index: loads it from disk or builds it, keeps it current
/// with FSEvents, and saves it. Callbacks arrive on the main queue.
public final class IndexService: @unchecked Sendable {
    public enum Phase: Sendable, Equatable {
        case starting
        case loading
        case scanning(Int)
        case ready
        case failed(String)
    }

    public struct Status: Sendable, Equatable {
        public var phase: Phase = .starting
        public var fileCount: Int = 0
        public var builtAt: Date?
        public var lastChange: Date?
        public var isRebuildingInBackground = false
        /// Scanning folders macOS may ask permission for.
        public var isAddingProtectedFolders = false
        public init() {}
    }

    public var onStatus: (@Sendable (Status) -> Void)?
    public var onChange: (@Sendable () -> Void)?

    public let cacheURL: URL
    public private(set) var configuration: IndexConfiguration

    private let lock = NSLock()
    private var _index: FileIndex?
    private var status = Status()

    private let work = DispatchQueue(label: "mfe.index.work", qos: .utility)
    private var watcher: FSEventsWatcher?
    private var building: CancellationFlag?

    private let pendingLock = NSLock()
    private var pending: [String: Bool] = [:]
    private var pendingMaxId: UInt64 = 0
    private var flushScheduled = false
    private var needsRebuild = false
    private var dirty = false

    // Folders that may show a permission prompt (see promptProtectedFolders).
    private var deferredRoots: Set<String> = []     // pendingLock
    private var protectedAllowed = false            // work queue
    private var protectedRunning = false            // work queue
    private weak var protectedScanned: FileIndex?   // work queue
    private let protectedQueue = DispatchQueue(label: "mfe.index.protected", qos: .utility)

    /// Supplies the key that encrypts the saved index. If it returns nil the
    /// index is kept in memory only and rebuilt at each launch.
    private let keyProvider: @Sendable () -> SymmetricKey?
    private var cachedKey: SymmetricKey?
    private var keyLoaded = false

    public init(configuration: IndexConfiguration, cacheURL: URL,
                keyProvider: @escaping @Sendable () -> SymmetricKey?) {
        self.configuration = configuration
        self.cacheURL = cacheURL
        self.keyProvider = keyProvider
    }

    /// Called on the work queue only.
    private var key: SymmetricKey? {
        if !keyLoaded {
            cachedKey = keyProvider()
            keyLoaded = true
        }
        return cachedKey
    }

    public var index: FileIndex? { lock.withLock { _index } }
    public var currentStatus: Status { lock.withLock { status } }

    // MARK: - Lifecycle

    public func start() {
        work.async { [self] in
            update { $0.phase = .loading }
            let uuid = FSEventsWatcher.volumeUUID(for: NSHomeDirectory())
            let loaded = key.flatMap { try? IndexStore.load(from: cacheURL, key: $0) }
            if let loaded, loaded.configSignature == configuration.signature,
               !uuid.isEmpty, loaded.volumeUUID == uuid,
               loaded.tombstoneRatio < 0.25 {
                lock.withLock { _index = loaded }
                noteDeferred(loaded)
                update {
                    $0.phase = .ready
                    $0.fileCount = loaded.liveCount
                    $0.builtAt = loaded.builtAt
                }
                notifyChange()
                startWatcher(since: loaded.lastEventId)
                scanProtectedIfNeeded()
            } else {
                // A file this build can't read (an older format, or one made
                // with a key it may not use) is removed now, not at next save.
                if loaded == nil { try? FileManager.default.removeItem(at: cacheURL) }
                startRebuild()
            }
            scheduleAutosave()
        }
    }

    /// Rebuilds from scratch in the background. The old index stays usable.
    public func rebuild(with newConfiguration: IndexConfiguration? = nil) {
        work.async { [self] in
            if let c = newConfiguration { configuration = c }
            startRebuild()
        }
    }

    /// Saves now if anything changed. Safe to call at quit.
    public func saveNow() {
        work.sync { saveIfDirty(force: false) }
    }

    // MARK: - Search

    /// Runs a search on the calling thread. Returns nil if cancelled or not ready.
    public func search(_ text: String, options: SearchOptions, cancel: CancellationFlag? = nil) -> SearchResult? {
        guard let idx = index else { return nil }
        return SearchEngine.search(text, options: options, in: idx, cancel: cancel)
    }

    // MARK: - Building

    private func startRebuild() {
        building?.cancel()
        let flag = CancellationFlag()
        building = flag
        let config = configuration
        let hadIndex = index != nil
        update {
            if hadIndex { $0.isRebuildingInBackground = true } else { $0.phase = .scanning(0) }
        }
        DispatchQueue.global(qos: .utility).async { [self] in
            let startId = FSEventsWatcher.currentEventId
            let uuid = FSEventsWatcher.volumeUUID(for: NSHomeDirectory())
            let built = IndexBuilder.build(configuration: config, progress: { [weak self] n in
                guard let self, !hadIndex else { return }
                self.update { $0.phase = .scanning(n) }
            }, cancel: flag)
            guard let idx = built else { return }
            idx.lastEventId = startId
            idx.volumeUUID = uuid
            work.async { [self] in
                guard building === flag else { return }
                building = nil
                lock.withLock { _index = idx }
                noteDeferred(idx)
                dirty = true
                update {
                    $0.phase = .ready
                    $0.fileCount = idx.liveCount
                    $0.builtAt = idx.builtAt
                    $0.isRebuildingInBackground = false
                }
                notifyChange()
                // Replays whatever changed while the scan ran.
                startWatcher(since: startId)
                saveIfDirty(force: true)
                scanProtectedIfNeeded()
            }
        }
    }

    // MARK: - Watching

    private func startWatcher(since: UInt64) {
        let w = watcher ?? FSEventsWatcher { [weak self] changes in self?.receive(changes) }
        watcher = w
        w.start(paths: configuration.roots, since: since)
    }

    private func receive(_ changes: [FSChange]) {
        let cacheDir = cacheURL.deletingLastPathComponent().path
        pendingLock.lock()
        for c in changes {
            pendingMaxId = max(pendingMaxId, c.id)
            if c.historyDone { continue }
            if c.eventsWereDropped || c.idsWrapped {
                needsRebuild = true
                continue
            }
            let path = FileIndex.normalize(path: c.path)
            if path.hasPrefix(cacheDir) { continue }
            if c.mustScanSubdirectories && path == "/" {
                needsRebuild = true
                continue
            }
            pending[path] = (pending[path] ?? false) || c.mustScanSubdirectories
        }
        let schedule = !flushScheduled
        flushScheduled = true
        pendingLock.unlock()
        if schedule {
            work.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.flush() }
        }
    }

    private func flush() {
        pendingLock.lock()
        let batch = pending
        let maxId = pendingMaxId
        let rebuildNeeded = needsRebuild
        pending = [:]
        needsRebuild = false
        flushScheduled = false
        pendingLock.unlock()

        if rebuildNeeded {
            startRebuild()
            return
        }
        guard let idx = index else { return }
        var dirs = batch.map { (path: $0.key, recursive: $0.value) }
        // Leave folders that wait for a permission answer to the protected scan.
        let deferred = pendingLock.withLock { deferredRoots }
        if !deferred.isEmpty {
            dirs = dirs.filter { d in !deferred.contains { d.path == $0 || d.path.hasPrefix($0 + "/") } }
        }
        let changes = dirs.isEmpty ? 0 : idx.refresh(directories: dirs, configuration: configuration, skipping: deferred)
        idx.lock.write { idx.lastEventId = max(idx.lastEventId, maxId) }
        dirty = true
        if changes > 0 {
            update {
                $0.fileCount = idx.liveCount
                $0.lastChange = Date()
            }
            notifyChange()
            if idx.tombstoneRatio > 0.25 && building == nil { startRebuild() }
        }
    }

    // MARK: - Folders behind permission prompts

    /// Lets the service read Desktop, Documents and other folders where macOS
    /// may ask the user first. The app calls this once the user has seen the
    /// welcome screen, so prompts don't appear out of nowhere.
    public func allowProtectedFolders() {
        work.async { [self] in
            protectedAllowed = true
            scanProtectedIfNeeded()
        }
    }

    /// Remembers which protected folders this index hasn't listed yet.
    private func noteDeferred(_ idx: FileIndex) {
        let list = configuration.promptProtectedFolders.filter { idx.isUnlisted(path: $0) }
        pendingLock.withLock { deferredRoots = Set(list) }
    }

    /// Lists the protected folders one at a time on their own queue. A folder
    /// may wait for the user to answer a prompt; nothing else waits with it.
    private func scanProtectedIfNeeded() {
        guard protectedAllowed, !protectedRunning, let idx = index, idx !== protectedScanned else { return }
        protectedScanned = idx
        let paths = configuration.promptProtectedFolders.filter { idx.isUnlisted(path: $0) }
        guard !paths.isEmpty else {
            pendingLock.withLock { deferredRoots = [] }
            return
        }
        protectedRunning = true
        update { $0.isAddingProtectedFolders = true }
        let config = configuration
        protectedQueue.async { [self] in
            for path in paths {
                let changes = idx.refresh(directories: [(path: path, recursive: true)], configuration: config)
                _ = pendingLock.withLock { deferredRoots.remove(path) }
                guard changes > 0 else { continue }
                work.async { [self] in
                    guard index === idx else { return }
                    dirty = true
                    update { $0.fileCount = idx.liveCount }
                    notifyChange()
                }
            }
            work.async { [self] in
                protectedRunning = false
                update { $0.isAddingProtectedFolders = false }
                saveIfDirty(force: false)
                scanProtectedIfNeeded()  // in case the index was rebuilt meanwhile
            }
        }
    }

    // MARK: - Saving

    private func scheduleAutosave() {
        work.asyncAfter(deadline: .now() + 300) { [weak self] in
            guard let self else { return }
            self.saveIfDirty(force: false)
            self.scheduleAutosave()
        }
    }

    private func saveIfDirty(force: Bool) {
        guard force || dirty, let idx = index else { return }
        guard let key else {
            // No key: never write the file names to disk unencrypted.
            try? FileManager.default.removeItem(at: cacheURL)
            return
        }
        do {
            try IndexStore.save(idx, to: cacheURL, key: key)
            dirty = false
        } catch {
            NSLog("MacFileExplorer: could not save index: \(error)")
        }
    }

    // MARK: - Notifications

    private func update(_ change: (inout Status) -> Void) {
        let snapshot: Status = lock.withLock {
            change(&status)
            return status
        }
        let cb = onStatus
        DispatchQueue.main.async { cb?(snapshot) }
    }

    private func notifyChange() {
        let cb = onChange
        DispatchQueue.main.async { cb?() }
    }
}
