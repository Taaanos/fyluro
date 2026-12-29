import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum POSIXFileIOError: Error, Equatable, Sendable {
    case readFailed(errno: Int32)
    case writeFailed(errno: Int32)
    case zeroBytesWritten
}

// Guarded by NSLock so parallel copy/verify and dual-disk plan workers can safely share buffers.
final class ReusableIOBufferPool: @unchecked Sendable {
    let bufferSize: Int
    private let lock = NSLock()
    private var available: [[UInt8]] = []
    private var allocationCount = 0

    init(bufferSize: Int) {
        self.bufferSize = max(1, bufferSize)
    }

    var allocatedBufferCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return allocationCount
    }

    func withBuffer<T>(_ body: (inout [UInt8]) throws -> T) rethrows -> T {
        var buffer = checkout()
        defer { checkin(&buffer) }
        return try body(&buffer)
    }

    private func checkout() -> [UInt8] {
        lock.lock()
        if let recycled = available.popLast() {
            lock.unlock()
            return recycled
        }
        allocationCount += 1
        let size = bufferSize
        lock.unlock()
        return [UInt8](repeating: 0, count: size)
    }

    private func checkin(_ buffer: inout [UInt8]) {
        guard buffer.count == bufferSize else {
            buffer = []
            return
        }
        lock.lock()
        available.append(buffer)
        // Clear caller reference before unlocking so the next worker gets unique ownership without CoW.
        buffer = []
        lock.unlock()
    }
}

enum POSIXFileIO {
    enum PreallocateOutcome: Equatable, Sendable {
        case contiguousApplied
        case nonContiguousApplied
        case unsupported
        case skipped
        case failed(errno: Int32)
    }

    typealias ReadFunction = (Int32, UnsafeMutableRawPointer, Int) -> Int
    typealias WriteFunction = (Int32, UnsafeRawPointer, Int) -> Int
    #if canImport(Darwin)
    typealias PreallocateFunction = (Int32, UnsafeMutablePointer<fstore_t>) -> Int32
    #endif

    #if canImport(Darwin)
    static func preallocate(
        _ fd: Int32,
        length: Int64,
        preallocateOp: PreallocateFunction = systemPreallocate
    ) -> PreallocateOutcome {
        guard length > 0, let requestedLength = off_t(exactly: length) else {
            return .skipped
        }

        // Omit F_ALLOCATEPERSIST so close() releases unused blocks on failure or cancel (I-7).
        var contiguousStore = fstore_t(
            fst_flags: UInt32(F_ALLOCATECONTIG | F_ALLOCATEALL),
            fst_posmode: F_PEOFPOSMODE,
            fst_offset: 0,
            fst_length: requestedLength,
            fst_bytesalloc: 0
        )
        if preallocateOp(fd, &contiguousStore) != -1 {
            return .contiguousApplied
        }

        let firstCode = errno
        if firstCode == ENOTSUP || firstCode == EOPNOTSUPP || firstCode == ENOTTY {
            return .unsupported
        }

        var fallbackStore = fstore_t(
            fst_flags: UInt32(F_ALLOCATEALL),
            fst_posmode: F_PEOFPOSMODE,
            fst_offset: 0,
            fst_length: requestedLength,
            fst_bytesalloc: 0
        )
        if preallocateOp(fd, &fallbackStore) != -1 {
            return .nonContiguousApplied
        }

        let fallbackCode = errno
        if fallbackCode == ENOTSUP || fallbackCode == EOPNOTSUPP || fallbackCode == ENOTTY {
            return .unsupported
        }
        return .failed(errno: fallbackCode)
    }

    static func systemPreallocate(_ fd: Int32, _ store: UnsafeMutablePointer<fstore_t>) -> Int32 {
        fcntl(fd, F_PREALLOCATE, store)
    }
    #else
    static func preallocate(_ fd: Int32, length: Int64) -> PreallocateOutcome {
        guard length > 0 else {
            return .skipped
        }
        return .unsupported
    }
    #endif

    static func readChunk(
        from fd: Int32,
        into buffer: inout [UInt8],
        maxBytes: Int? = nil,
        readFn: ReadFunction = systemRead
    ) throws -> Int {
        let requestedCount = min(buffer.count, maxBytes ?? buffer.count)
        guard requestedCount > 0 else {
            return 0
        }

        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return -1
                }
                return readFn(fd, baseAddress, requestedCount)
            }

            if bytesRead < 0 {
                let code = errno
                if code == EINTR {
                    continue
                }
                throw POSIXFileIOError.readFailed(errno: code)
            }

            return bytesRead
        }
    }

    static func writeAll(
        to fd: Int32,
        from buffer: [UInt8],
        count: Int,
        writeFn: WriteFunction = systemWrite
    ) throws {
        guard count > 0 else {
            return
        }
        try buffer.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                throw POSIXFileIOError.writeFailed(errno: EINVAL)
            }
            try writeAll(to: fd, pointer: baseAddress, count: count, writeFn: writeFn)
        }
    }

    static func writeAll(
        to fd: Int32,
        data: Data,
        writeFn: WriteFunction = systemWrite
    ) throws {
        guard !data.isEmpty else {
            return
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                throw POSIXFileIOError.writeFailed(errno: EINVAL)
            }
            try writeAll(to: fd, pointer: baseAddress, count: rawBuffer.count, writeFn: writeFn)
        }
    }

    static func writeAll(
        to fd: Int32,
        pointer: UnsafeRawPointer,
        count: Int,
        writeFn: WriteFunction = systemWrite
    ) throws {
        guard count > 0 else {
            return
        }

        var written = 0
        while written < count {
            let writeCount = writeFn(fd, pointer.advanced(by: written), count - written)
            if writeCount < 0 {
                let code = errno
                if code == EINTR {
                    continue
                }
                throw POSIXFileIOError.writeFailed(errno: code)
            }
            if writeCount == 0 {
                throw POSIXFileIOError.zeroBytesWritten
            }
            written += writeCount
        }
    }

    static func clearNonBlockingFlag(on fd: Int32) {
        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags >= 0, (currentFlags & O_NONBLOCK) != 0 {
            _ = fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK)
        }
    }

    static func errnoMessage(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    static func lastErrnoMessage() -> String {
        errnoMessage(errno)
    }

    static func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        return Darwin.read(fd, buffer, count)
        #else
        return Glibc.read(fd, buffer, count)
        #endif
    }

    static func systemWrite(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        return Darwin.write(fd, buffer, count)
        #else
        return Glibc.write(fd, buffer, count)
        #endif
    }
}
