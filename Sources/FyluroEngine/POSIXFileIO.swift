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

enum POSIXFileIO {
    typealias ReadFunction = (Int32, UnsafeMutableRawPointer, Int) -> Int
    typealias WriteFunction = (Int32, UnsafeRawPointer, Int) -> Int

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
