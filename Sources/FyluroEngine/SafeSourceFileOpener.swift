import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum SafeSourceFileOpenerError: Error, Equatable, Sendable {
    case symlinkNotAllowed(path: String)
    case openFailed(path: String, errno: Int32)
    case statFailed(path: String, errno: Int32)
    case nonRegularFile(path: String)
    case sizeMismatch(path: String, expectedBytes: Int64, actualBytes: Int64)
}

struct OpenedSourceFile {
    let fileDescriptor: Int32
    let sizeBytes: Int64
}

struct SafeSourceFileOpener {
    init() {}

    // Always open source files read-only without following symlinks (I-1).
    func openRegularFileForRead(
        atPath path: String,
        expectedBytes: Int64? = nil
    ) throws -> OpenedSourceFile {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            let openErr = errno
            if openErr == ELOOP {
                throw SafeSourceFileOpenerError.symlinkNotAllowed(path: path)
            }
            throw SafeSourceFileOpenerError.openFailed(path: path, errno: openErr)
        }

        var attributes = stat()
        guard fstat(fd, &attributes) == 0 else {
            let statErr = errno
            close(fd)
            throw SafeSourceFileOpenerError.statFailed(path: path, errno: statErr)
        }

        guard (attributes.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            throw SafeSourceFileOpenerError.nonRegularFile(path: path)
        }

        // Clear O_NONBLOCK after verifying S_IFREG so subsequent reads block normally.
        POSIXFileIO.clearNonBlockingFlag(on: fd)

        let actualBytes = Int64(attributes.st_size)
        if let expectedBytes, actualBytes != expectedBytes {
            close(fd)
            throw SafeSourceFileOpenerError.sizeMismatch(
                path: path,
                expectedBytes: expectedBytes,
                actualBytes: actualBytes
            )
        }

        return OpenedSourceFile(fileDescriptor: fd, sizeBytes: actualBytes)
    }
}
