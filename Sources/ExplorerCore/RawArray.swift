import Foundation
import os

/// A growable array of trivial values in one malloc'd block.
/// No copy-on-write, so large buffers never get copied by accident.
/// Not thread-safe: guard it with `ReadWriteLock`.
final class RawArray<T> {
    private(set) var base: UnsafeMutablePointer<T>
    private(set) var count: Int = 0
    private(set) var capacity: Int

    init(capacity: Int = 1024) {
        self.capacity = max(capacity, 16)
        let raw = malloc(self.capacity * MemoryLayout<T>.stride)!
        base = raw.bindMemory(to: T.self, capacity: self.capacity)
    }

    deinit { free(base) }

    func reserveCapacity(_ needed: Int) {
        guard needed > capacity else { return }
        var newCapacity = capacity * 2
        while newCapacity < needed { newCapacity *= 2 }
        let raw = realloc(UnsafeMutableRawPointer(base), newCapacity * MemoryLayout<T>.stride)!
        base = raw.bindMemory(to: T.self, capacity: newCapacity)
        capacity = newCapacity
    }

    /// Gives back unused capacity, keeping a little room to grow.
    func shrinkToFit(slack: Int = 4096) {
        let target = max(count + slack, 16)
        guard target < capacity else { return }
        let raw = realloc(UnsafeMutableRawPointer(base), target * MemoryLayout<T>.stride)!
        base = raw.bindMemory(to: T.self, capacity: target)
        capacity = target
    }

    @inline(__always) func append(_ value: T) {
        if count == capacity { reserveCapacity(count + 1) }
        (base + count).initialize(to: value)
        count += 1
    }

    func append(contentsOf pointer: UnsafePointer<T>, count n: Int) {
        guard n > 0 else { return }
        reserveCapacity(count + n)
        (base + count).initialize(from: pointer, count: n)
        count += n
    }

    func append(contentsOf array: [T]) {
        array.withUnsafeBufferPointer { buf in
            if let p = buf.baseAddress { append(contentsOf: p, count: buf.count) }
        }
    }

    @inline(__always) subscript(i: Int) -> T {
        get { base[i] }
        set { base[i] = newValue }
    }

    var byteCount: Int { count * MemoryLayout<T>.stride }

    /// Replaces the contents with raw bytes (used when loading from disk).
    func load(from bytes: UnsafeRawBufferPointer) {
        let n = bytes.count / MemoryLayout<T>.stride
        count = 0
        reserveCapacity(n)
        if n > 0, let src = bytes.baseAddress {
            memcpy(UnsafeMutableRawPointer(base), src, n * MemoryLayout<T>.stride)
        }
        count = n
    }
}

/// A pthread read-write lock. Many readers or one writer.
final class ReadWriteLock: @unchecked Sendable {
    private let lock: UnsafeMutablePointer<pthread_rwlock_t>

    init() {
        lock = .allocate(capacity: 1)
        pthread_rwlock_init(lock, nil)
    }

    deinit {
        pthread_rwlock_destroy(lock)
        lock.deallocate()
    }

    @inline(__always) func read<R>(_ body: () throws -> R) rethrows -> R {
        pthread_rwlock_rdlock(lock)
        defer { pthread_rwlock_unlock(lock) }
        return try body()
    }

    @inline(__always) func write<R>(_ body: () throws -> R) rethrows -> R {
        pthread_rwlock_wrlock(lock)
        defer { pthread_rwlock_unlock(lock) }
        return try body()
    }
}

/// A flag a caller sets to stop a long search or scan.
public final class CancellationFlag: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    public init() {}
    public var isCancelled: Bool { state.withLock { $0 } }
    public func cancel() { state.withLock { $0 = true } }
}
