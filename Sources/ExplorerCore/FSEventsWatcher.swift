import CoreServices
import Foundation

public struct FSChange: Sendable {
    public let path: String
    public let flags: FSEventStreamEventFlags
    public let id: FSEventStreamEventId

    public var mustScanSubdirectories: Bool { flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
    public var eventsWereDropped: Bool {
        flags & UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped) != 0
    }
    public var idsWrapped: Bool { flags & UInt32(kFSEventStreamEventFlagEventIdsWrapped) != 0 }
    public var historyDone: Bool { flags & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 }
    public var isMountChange: Bool {
        flags & UInt32(kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount) != 0
    }
}

/// Watches folders with FSEvents and reports changed directories in batches.
public final class FSEventsWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "mfe.fsevents", qos: .utility)
    /// Kept alive by the stream itself, so an event that arrives while the
    /// watcher goes away has something to call.
    private final class Box: Sendable {
        let handler: @Sendable ([FSChange]) -> Void
        init(_ h: @escaping @Sendable ([FSChange]) -> Void) { handler = h }
    }
    private let box: Box

    public init(handler: @escaping @Sendable ([FSChange]) -> Void) {
        box = Box(handler)
    }

    deinit { stop() }

    public static var currentEventId: UInt64 { FSEventsGetCurrentEventId() }

    /// The FSEvents UUID of the volume that holds `path`. Event IDs are only
    /// meaningful for the same UUID.
    public static func volumeUUID(for path: String) -> String {
        var st = stat()
        guard stat(path, &st) == 0, let uuid = FSEventsCopyUUIDForDevice(st.st_dev) else { return "" }
        return CFUUIDCreateString(nil, uuid) as String? ?? ""
    }

    /// Starts watching. `since` replays history from that event ID; pass nil
    /// to see only new changes.
    public func start(paths: [String], since: UInt64?, latency: TimeInterval = 1.5) {
        stop()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                           retain: { info in
                                               info.map { UnsafeRawPointer(Unmanaged<Box>.fromOpaque($0).retain().toOpaque()) }
                                           },
                                           release: { info in if let info { Unmanaged<Box>.fromOpaque(info).release() } }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, pathsPtr, flagsPtr, idsPtr in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(pathsPtr, to: NSArray.self) as? [String] ?? []
            var changes: [FSChange] = []
            changes.reserveCapacity(count)
            for i in 0..<count where i < paths.count {
                changes.append(FSChange(path: paths[i], flags: flagsPtr[i], id: idsPtr[i]))
            }
            box.handler(changes)
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        let sinceId = since.map { FSEventStreamEventId($0) } ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, paths as CFArray,
                                          sinceId, latency, flags) else { return }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
    }

    public func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }
}
