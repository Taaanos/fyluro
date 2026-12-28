import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

protocol DestinationIngestLockToken: Sendable {
    func release()
}

enum DestinationIngestLockResult: Sendable {
    case acquired(any DestinationIngestLockToken)
    case alreadyLocked
}

protocol DestinationIngestLocking: Sendable {
    func acquire(
        destinationURL: URL,
        canonicalPath: String,
        logger: any IngestLogging
    ) -> DestinationIngestLockResult
}

struct NoopDestinationIngestLockToken: DestinationIngestLockToken {
    func release() {}
}

// Thread-safe: NSLock guards fileDescriptor so release() and deinit unlock and close the descriptor at most once.
final class FileDescriptorDestinationIngestLockToken: DestinationIngestLockToken, @unchecked Sendable {
    private let lock = NSLock()
    private var fileDescriptor: Int32
    private let unlockAndClose: @Sendable (Int32) -> Void

    init(
        fileDescriptor: Int32,
        unlockAndClose: @escaping @Sendable (Int32) -> Void
    ) {
        self.fileDescriptor = fileDescriptor
        self.unlockAndClose = unlockAndClose
    }

    func release() {
        let fdToRelease: Int32
        lock.lock()
        fdToRelease = fileDescriptor
        fileDescriptor = -1
        lock.unlock()

        if fdToRelease >= 0 {
            unlockAndClose(fdToRelease)
        }
    }

    deinit {
        release()
    }
}

struct SystemDestinationIngestLockManager: DestinationIngestLocking {
    typealias OpenDirectory = @Sendable (String) -> Int32
    typealias OpenFallbackFile = @Sendable (String) -> Int32
    typealias FlockDescriptor = @Sendable (Int32, Int32) -> Int32
    typealias CloseDescriptor = @Sendable (Int32) -> Void

    let fallbackLockDirectory: URL
    private let openDirectory: OpenDirectory
    private let openFallbackFile: OpenFallbackFile
    private let flockDescriptor: FlockDescriptor
    private let closeDescriptor: CloseDescriptor

    init(
        fallbackLockDirectory: URL = SystemDestinationIngestLockManager.defaultFallbackLockDirectory(),
        openDirectory: @escaping OpenDirectory = { path in
            open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        },
        openFallbackFile: @escaping OpenFallbackFile = { path in
            open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        },
        flockDescriptor: @escaping FlockDescriptor = { fd, operation in
            flock(fd, operation)
        },
        closeDescriptor: @escaping CloseDescriptor = { fd in
            _ = close(fd)
        }
    ) {
        self.fallbackLockDirectory = fallbackLockDirectory
        self.openDirectory = openDirectory
        self.openFallbackFile = openFallbackFile
        self.flockDescriptor = flockDescriptor
        self.closeDescriptor = closeDescriptor
    }

    static func defaultFallbackLockDirectory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fyluro", isDirectory: true)
            .appendingPathComponent("_ingest_locks", isDirectory: true)
    }

    func acquire(
        destinationURL: URL,
        canonicalPath: String,
        logger: any IngestLogging
    ) -> DestinationIngestLockResult {
        // I-9 and App Sandbox boundary: flock on the existing destination directory vnode writes zero
        // bytes to the destination drive and blocks concurrent sandboxed app and unsandboxed CLI runs.
        let dirFD = openDirectory(destinationURL.path)
        if dirFD >= 0 {
            if flockDescriptor(dirFD, LOCK_EX | LOCK_NB) == 0 {
                let flockFn = flockDescriptor
                let closeFn = closeDescriptor
                return .acquired(FileDescriptorDestinationIngestLockToken(
                    fileDescriptor: dirFD,
                    unlockAndClose: { fd in
                        _ = flockFn(fd, LOCK_UN)
                        closeFn(fd)
                    }
                ))
            }

            let err = errno
            closeDescriptor(dirFD)

            if err == EWOULDBLOCK || err == EAGAIN {
                return .alreadyLocked
            }

            if err == ENOTSUP || err == EOPNOTSUPP || err == EINVAL {
                logger.warn(
                    "destination_directory_lock_unsupported_fallback",
                    metadata: [
                        "destination": canonicalPath,
                        "errno": String(err),
                    ]
                )
            } else {
                logger.warn(
                    "destination_directory_lock_failed_fallback",
                    metadata: [
                        "destination": canonicalPath,
                        "errno": String(err),
                    ]
                )
            }
        }

        return acquireLocalFallbackLock(canonicalPath: canonicalPath, logger: logger)
    }

    private func acquireLocalFallbackLock(
        canonicalPath: String,
        logger: any IngestLogging
    ) -> DestinationIngestLockResult {
        let lockFileURL = fallbackLockFileURL(forCanonicalPath: canonicalPath)
        do {
            try FileManager.default.createDirectory(
                at: fallbackLockDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            logger.warn(
                "destination_fallback_lock_directory_failed",
                metadata: [
                    "path": fallbackLockDirectory.path,
                    "error": error.localizedDescription,
                ]
            )
            return .acquired(NoopDestinationIngestLockToken())
        }

        let fd = openFallbackFile(lockFileURL.path)
        guard fd >= 0 else {
            let err = errno
            logger.warn(
                "destination_fallback_lock_open_failed",
                metadata: [
                    "path": lockFileURL.path,
                    "errno": String(err),
                ]
            )
            return .acquired(NoopDestinationIngestLockToken())
        }

        if flockDescriptor(fd, LOCK_EX | LOCK_NB) == 0 {
            let flockFn = flockDescriptor
            let closeFn = closeDescriptor
            // Keep the lock file in place on release to avoid flock unlink races between waiters.
            return .acquired(FileDescriptorDestinationIngestLockToken(
                fileDescriptor: fd,
                unlockAndClose: { lockedFD in
                    _ = flockFn(lockedFD, LOCK_UN)
                    closeFn(lockedFD)
                }
            ))
        }

        let err = errno
        closeDescriptor(fd)
        if err == EWOULDBLOCK || err == EAGAIN {
            return .alreadyLocked
        }

        logger.warn(
            "destination_fallback_lock_failed",
            metadata: [
                "path": lockFileURL.path,
                "errno": String(err),
            ]
        )
        return .acquired(NoopDestinationIngestLockToken())
    }

    func fallbackLockFileURL(forCanonicalPath canonicalPath: String) -> URL {
        let normalizedKey = normalizedLockKey(forCanonicalPath: canonicalPath)
        let digest = SHA256.hash(data: Data(normalizedKey.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return fallbackLockDirectory.appendingPathComponent("\(hex).lock", isDirectory: false)
    }

    private func normalizedLockKey(forCanonicalPath canonicalPath: String) -> String {
        let url = URL(fileURLWithPath: canonicalPath, isDirectory: true).standardizedFileURL
        let fileManager = FileManager.default
        var probeURL = url
        while probeURL.path != "/" && !fileManager.fileExists(atPath: probeURL.path) {
            probeURL = probeURL.deletingLastPathComponent()
        }
        let caseSensitive = (try? probeURL.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames ?? false
        return caseSensitive ? url.path : url.path.lowercased()
    }
}
