import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum POSIXCacheControl {
    enum Outcome: Equatable, Sendable {
        case applied
        case unsupported
        case failed(errno: Int32)
    }

    static func disableOSCache(
        _ fd: Int32,
        disableOp: (Int32) -> Int32 = systemDisableOSCache
    ) -> Outcome {
        #if canImport(Darwin)
        if disableOp(fd) == 0 {
            return .applied
        }
        let code = errno
        if code == ENOTSUP || code == EINVAL || code == ENOTTY {
            return .unsupported
        }
        return .failed(errno: code)
        #else
        return .unsupported
        #endif
    }

    static func disableOSCacheAllowingUnsupported(
        _ fd: Int32,
        disableOp: (Int32) -> Int32 = systemDisableOSCache
    ) -> Int32 {
        switch disableOSCache(fd, disableOp: disableOp) {
        case .applied, .unsupported:
            return 0
        case .failed(let code):
            errno = code
            return -1
        }
    }

    static func systemDisableOSCache(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return fcntl(fd, F_NOCACHE, 1)
        #else
        errno = ENOTSUP
        return -1
        #endif
    }
}
