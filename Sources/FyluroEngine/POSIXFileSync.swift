import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum POSIXFileSync {
    enum FullSyncOutcome: Equatable, Sendable {
        case fullSyncApplied
        case fallbackFsyncApplied
        case failed(errno: Int32)
    }

    enum FileSyncOutcome: Equatable, Sendable {
        case applied
        case failed(errno: Int32)
    }

    static func syncVolumeWithFullSyncFallback(
        _ fd: Int32,
        fullSyncOp: (Int32) -> Int32 = systemFullSync,
        fsyncOp: (Int32) -> Int32 = systemFsync
    ) -> FullSyncOutcome {
        #if canImport(Darwin)
        while true {
            if fullSyncOp(fd) == 0 {
                return .fullSyncApplied
            }
            let code = errno
            if code == EINTR {
                continue
            }
            if code != ENOTSUP && code != EINVAL && code != ENOTTY {
                return .failed(errno: code)
            }
            break
        }
        #endif

        switch syncFile(fd, fsyncOp: fsyncOp) {
        case .applied:
            return .fallbackFsyncApplied
        case .failed(let code):
            return .failed(errno: code)
        }
    }

    static func syncFile(
        _ fd: Int32,
        fsyncOp: (Int32) -> Int32 = systemFsync
    ) -> FileSyncOutcome {
        while true {
            if fsyncOp(fd) == 0 {
                return .applied
            }
            let code = errno
            if code == EINTR {
                continue
            }
            return .failed(errno: code)
        }
    }

    static func sync(
        _ fd: Int32,
        fullSync: Bool,
        fullSyncOp: (Int32) -> Int32 = systemFullSync,
        fsyncOp: (Int32) -> Int32 = systemFsync
    ) -> FileSyncOutcome {
        guard fullSync else {
            return syncFile(fd, fsyncOp: fsyncOp)
        }

        switch syncVolumeWithFullSyncFallback(fd, fullSyncOp: fullSyncOp, fsyncOp: fsyncOp) {
        case .fullSyncApplied, .fallbackFsyncApplied:
            return .applied
        case .failed(let code):
            return .failed(errno: code)
        }
    }

    static func syncAllowingFullSyncFallback(_ fd: Int32, fullSync: Bool) -> Int32 {
        switch sync(fd, fullSync: fullSync) {
        case .applied:
            return 0
        case .failed(let code):
            errno = code
            return -1
        }
    }

    static func systemFullSync(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return fcntl(fd, F_FULLFSYNC)
        #else
        errno = ENOTSUP
        return -1
        #endif
    }

    static func systemFsync(_ fd: Int32) -> Int32 {
        fsync(fd)
    }
}
